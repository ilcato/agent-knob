#include "bridge_client.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include "cJSON.h"
#include "esp_app_desc.h"
#include "esp_check.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_transport_ssl.h"
#include "esp_transport_ws.h"
#include "esp_websocket_client.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "mbedtls/ssl.h"
#include "mbedtls/ssl_ciphersuites.h"

#if !CONFIG_ESP_TLS_PSK_VERIFICATION || !CONFIG_MBEDTLS_CHACHAPOLY_C
#error "firmware/sdkconfig doesn't match sdkconfig.defaults: delete it and rebuild"
#endif

static const char *TAG = "bridge";

#define PROTOCOL_VERSION   2
#define RECONNECT_MIN_MS   1000
#define RECONNECT_MAX_MS   30000
#define SEND_TIMEOUT_MS    5000
/* An answer is sent within this time or discarded: less than the interface waits for the
 * outcome, so it can't be sent after the interface has said "not sent". */
#define RESPOND_MAX_MS     2000
/* Generous: with a weak signal, a packet lost during the handshake costs seconds. */
#define NETWORK_TIMEOUT_MS 20000
/* It travels unencrypted in the handshake: it says which key to use, it is not a secret. */
#define PSK_IDENTITY       "agent-knob"
/* With all the protocol's limits at their maximum it reaches about 750 KB: all in PSRAM. */
#define MESSAGE_MAX_BYTES  (1024 * 1024)

#define OPCODE_CONTINUATION 0x0
#define OPCODE_TEXT         0x1

/* Close code of the bridge: see docs/protocol.md. */
#define CLOSE_BAD_PROTOCOL 4426

static esp_websocket_client_handle_t s_client;
static bridge_client_callbacks_t s_callbacks;
static char s_hello[256];
static int64_t s_connecting_since;
static int s_reconnect_ms = RECONNECT_MIN_MS;
/* Status to show when there is no accepted connection. */
static bridge_status_t s_idle_status = BRIDGE_CONNECTING;

/* The connection on which the bridge has answered the greeting, 0 if there is none. Every
 * connection has a new number: an answer composed for one is never sent on another. */
static atomic_uint s_connection;

typedef struct {
    char *text;
    unsigned connection;
    uint32_t response_id;
    int64_t deadline;  /* microseconds */
} outgoing_t;
static QueueHandle_t s_outgoing;

/* Incoming message, reassembled from the pieces delivered by the WebSocket. */
static char *s_message;
static size_t s_message_len;
static size_t s_message_capacity;

static void *json_malloc(size_t size)
{
    return heap_caps_malloc(size, MALLOC_CAP_SPIRAM);
}

static void set_reconnect_delay(int delay_ms)
{
    s_reconnect_ms = delay_ms;
    (void)esp_websocket_client_set_reconnect_timeout(s_client, delay_ms);
}

/* A separate task: whoever confirms holds the interface lock and can't wait for the network. */
static void send_task(void *arg)
{
    (void)arg;
    outgoing_t message;
    while (true) {
        if (xQueueReceive(s_outgoing, &message, portMAX_DELAY) != pdTRUE) {
            continue;
        }
        const int64_t left_ms = (message.deadline - esp_timer_get_time()) / 1000;
        const bool valid = left_ms > 0 && message.connection == atomic_load(&s_connection);
        if (valid && esp_websocket_client_send_text(s_client, message.text, (int)strlen(message.text),
                                                    pdMS_TO_TICKS(left_ms)) >= 0) {
            ESP_LOGI(TAG, "answer %u sent", (unsigned)message.response_id);
        } else {
            ESP_LOGW(TAG, "answer %u discarded", (unsigned)message.response_id);
        }
        cJSON_free(message.text);
    }
}

bool bridge_client_respond(const knob_response_t *response)
{
    outgoing_t message = {
        .connection = atomic_load(&s_connection),
        .response_id = response->id,
        .deadline = esp_timer_get_time() + RESPOND_MAX_MS * 1000LL,
    };
    if (s_outgoing == NULL || message.connection == 0) {
        return false;
    }
    message.text = knob_response_to_json(response);
    if (message.text == NULL) {
        return false;
    }
    if (xQueueSend(s_outgoing, &message, 0) != pdTRUE) {
        cJSON_free(message.text);
        return false;
    }
    return true;
}

static void handle_hello(const cJSON *message)
{
    static unsigned s_count;
    const char *name = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(message, "bridge"));
    const cJSON *time = cJSON_GetObjectItemCaseSensitive(message, "time");
    const cJSON *offset = cJSON_GetObjectItemCaseSensitive(message, "utcOffsetMin");
    ESP_LOGI(TAG, "greeting from bridge %s", name ? name : "?");
    set_reconnect_delay(RECONNECT_MIN_MS);
    s_idle_status = BRIDGE_CONNECTING;
    if (cJSON_IsNumber(time) && cJSON_IsNumber(offset)) {
        s_callbacks.on_hello(name ? name : "", (int64_t)time->valuedouble, offset->valueint);
    }
    if (atomic_load(&s_connection) == 0) {  /* the greeting repeats every hour on the same connection */
        atomic_store(&s_connection, ++s_count);
    }
    s_callbacks.on_status(BRIDGE_CONNECTED, 0);
}

static void handle_message(void)
{
    cJSON *root = cJSON_ParseWithLength(s_message, s_message_len);
    const char *type = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(root, "type"));
    if (type == NULL) {
        ESP_LOGW(TAG, "unrecognized message (%u bytes)", (unsigned)s_message_len);
    } else if (strcmp(type, "state") == 0) {
        knob_state_t *state = knob_state_from_json(root, s_message_len);
        if (state != NULL) {
            s_callbacks.on_state(state);
        } else {
            ESP_LOGE(TAG, "invalid state or out of memory");
        }
    } else if (strcmp(type, "alert") == 0) {
        knob_alert_t alert;
        const char *kind = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(root, "kind"));
        if (knob_alert_from_string(kind, &alert)) {
            const char *id = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(root, "requestId"));
            s_callbacks.on_alert(alert, id != NULL ? knob_id_hash(id) : 0);
        }
    } else if (strcmp(type, "result") == 0) {
        uint32_t response_id;
        char program[KNOB_PROGRAM_BYTES];
        const knob_result_t result = knob_result_from_json(root, &response_id, program);
        s_callbacks.on_result(response_id, result, program);
    } else if (strcmp(type, "hello") == 0) {
        handle_hello(root);
    }
    cJSON_Delete(root);
}

static bool append(const char *data, size_t len)
{
    size_t needed = s_message_len + len;
    if (needed > MESSAGE_MAX_BYTES) {
        return false;
    }
    if (needed > s_message_capacity) {
        size_t capacity = s_message_capacity ? s_message_capacity : 16 * 1024;
        while (capacity < needed) {
            capacity *= 2;
        }
        char *grown = heap_caps_realloc(s_message, capacity, MALLOC_CAP_SPIRAM);
        if (grown == NULL) {
            return false;
        }
        s_message = grown;
        s_message_capacity = capacity;
    }
    memcpy(s_message + s_message_len, data, len);
    s_message_len = needed;
    return true;
}

static void handle_data(const esp_websocket_event_data_t *event)
{
    /* true while the rest of a message that is too large is being skipped. */
    static bool discarding;

    if (event->op_code != OPCODE_TEXT && event->op_code != OPCODE_CONTINUATION) {
        return;
    }
    if (event->op_code == OPCODE_TEXT && event->payload_offset == 0) {
        s_message_len = 0;
        discarding = false;
    }
    if (!discarding && event->data_len > 0 && !append(event->data_ptr, (size_t)event->data_len)) {
        ESP_LOGE(TAG, "message too large: ignored");
        discarding = true;
    }
    bool frame_done = event->payload_offset + event->data_len >= event->payload_len;
    if (event->fin && frame_done && !discarding && s_message_len > 0) {
        handle_message();
        s_message_len = 0;
    }
}

/* Works out from a TLS error why the bridge is not right. An expired wait or a network drop
 * don't have one of these codes and change nothing. */
static void note_tls_error(const esp_websocket_error_codes_t *error)
{
    /* In the other cases the client doesn't fill in the TLS code. */
    if (error->error_type != WEBSOCKET_ERROR_TYPE_TCP_TRANSPORT) {
        return;
    }
    switch (error->esp_tls_stack_err) {
    /* The bridge has rejected our proof of the key, or its own doesn't match: whoever is answering
     * doesn't have the same key. */
    case -MBEDTLS_ERR_SSL_FATAL_ALERT_MESSAGE:
    case -MBEDTLS_ERR_SSL_INVALID_MAC:
        s_idle_status = BRIDGE_BAD_KEY;
        break;
    default:
        break;
    }
}

static void event_handler(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    (void)arg;
    (void)base;
    const esp_websocket_event_data_t *event = data;
    switch (id) {
    case WEBSOCKET_EVENT_CONNECTED:
        atomic_store(&s_connection, 0);
        ESP_LOGI(TAG, "encrypted connection opened in %lld ms (free stack: %u bytes)",
                 (esp_timer_get_time() - s_connecting_since) / 1000,
                 (unsigned)uxTaskGetStackHighWaterMark(NULL));
        if (esp_websocket_client_send_text(s_client, s_hello, (int)strlen(s_hello),
                                           pdMS_TO_TICKS(SEND_TIMEOUT_MS)) < 0) {
            ESP_LOGW(TAG, "greeting not sent");
        }
        break;
    case WEBSOCKET_EVENT_DATA:
        handle_data(event);
        break;
    case WEBSOCKET_EVENT_ERROR:
        /* From the second attempt on the code arrives here, and by the next event it is already cleared. */
        note_tls_error(&event->error_handle);
        break;
    case WEBSOCKET_EVENT_DISCONNECTED:
    case WEBSOCKET_EVENT_CLOSED:
        atomic_store(&s_connection, 0);
        /* A rejection stays visible during the following attempts too. */
        note_tls_error(&event->error_handle);
        if (event->close_status_code == CLOSE_BAD_PROTOCOL) {
            s_idle_status = BRIDGE_BAD_PROTOCOL;
        }
        s_callbacks.on_status(s_idle_status, (uint32_t)s_reconnect_ms);
        break;
    case WEBSOCKET_EVENT_BEFORE_CONNECT:
        s_connecting_since = esp_timer_get_time();
        /* Applies to the next attempt, if this one fails. */
        set_reconnect_delay(s_reconnect_ms * 2 > RECONNECT_MAX_MS ? RECONNECT_MAX_MS : s_reconnect_ms * 2);
        break;
    default:
        break;
    }
}

static esp_err_t build_hello(void)
{
    cJSON *root = cJSON_CreateObject();
    cJSON_AddStringToObject(root, "type", "hello");
    cJSON_AddNumberToObject(root, "protocol", PROTOCOL_VERSION);
    cJSON_AddStringToObject(root, "device", "agent-knob");
    cJSON_AddStringToObject(root, "firmware", esp_app_get_description()->version);
    bool ok = cJSON_PrintPreallocated(root, s_hello, sizeof(s_hello), false);
    cJSON_Delete(root);
    return ok ? ESP_OK : ESP_ERR_NO_MEM;
}

/* WebSocket over TLS with a pre-shared key, without certificates: the handshake succeeds only if
 * the bridge has the same key. The same choices are in
 * core/Sources/AgentKnobCore/KnobTLS.swift. */
static esp_transport_handle_t create_transport(const char *key)
{
    /* The transport keeps the pointers. A single suite: one without PSK would admit a fake bridge. */
    static const int SUITES[] = { MBEDTLS_TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256, 0 };
    static char s_key[MBEDTLS_PSK_MAX_LEN + 1];
    static psk_hint_key_t s_psk;
    if (strlcpy(s_key, key, sizeof(s_key)) >= sizeof(s_key)) {
        return NULL;
    }
    s_psk = (psk_hint_key_t){ .key = (const uint8_t *)s_key, .key_size = strlen(s_key), .hint = PSK_IDENTITY };

    esp_transport_handle_t tls = esp_transport_ssl_init();
    if (tls == NULL) {
        return NULL;
    }
    esp_transport_ssl_set_psk_key_hint(tls, &s_psk);
    esp_transport_ssl_set_ciphersuites_list(tls, SUITES);
    /* In place of the computer's address, which would otherwise travel unencrypted in the handshake. */
    esp_transport_ssl_set_common_name(tls, PSK_IDENTITY);

    esp_transport_handle_t websocket = esp_transport_ws_init(tls);
    const esp_transport_ws_config_t config = {
        .ws_path = "/",
        /* The client handles ping and close by itself. */
        .propagate_control_frames = true,
    };
    if (websocket == NULL || esp_transport_ws_set_config(websocket, &config) != ESP_OK) {
        return NULL;
    }
    return websocket;
}

esp_err_t bridge_client_start(const char *host, uint16_t port, const char *key,
                              const bridge_client_callbacks_t *callbacks)
{
    s_callbacks = *callbacks;
    /* The JSON tree is made of many small blocks: in PSRAM it takes no internal RAM from the Wi-Fi. */
    cJSON_Hooks hooks = { .malloc_fn = json_malloc, .free_fn = heap_caps_free };
    cJSON_InitHooks(&hooks);
    ESP_RETURN_ON_ERROR(build_hello(), TAG, "greeting");
    s_outgoing = xQueueCreate(1, sizeof(outgoing_t));
    ESP_RETURN_ON_FALSE(s_outgoing && xTaskCreate(send_task, "bridge_send", 6144, NULL, 5, NULL) == pdPASS,
                        ESP_ERR_NO_MEM, TAG, "sending");
    esp_transport_handle_t transport = create_transport(key);
    ESP_RETURN_ON_FALSE(transport, ESP_FAIL, TAG, "transport");

    const esp_websocket_client_config_t config = {
        .host = host,
        .port = port,
        .transport = WEBSOCKET_TRANSPORT_OVER_SSL,
        .ext_transport = transport,
        .enable_close_reconnect = true,
        .reconnect_timeout_ms = RECONNECT_MIN_MS,
        .network_timeout_ms = NETWORK_TIMEOUT_MS,
        .ping_interval_sec = 10,
        .pingpong_timeout_sec = 25,
        .buffer_size = 4096,
        .task_stack = 8192,
        .task_prio = 5,
        .task_name = "bridge",
    };
    s_client = esp_websocket_client_init(&config);
    ESP_RETURN_ON_FALSE(s_client, ESP_ERR_NO_MEM, TAG, "client");
    ESP_RETURN_ON_ERROR(esp_websocket_register_events(s_client, WEBSOCKET_EVENT_ANY, event_handler, NULL),
                        TAG, "events");
    return esp_websocket_client_start(s_client);
}
