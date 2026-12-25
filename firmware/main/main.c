/*
 * agent-knob: the knob's firmware (ESP32-P4-Knob-Touch-AMOLED-1.75).
 *
 * Network, knob, accelerometer and audio work in their own tasks; app_main receives their
 * events and passes them to the interface (ui/), which is the only one that owns the state. Touch
 * reaches the interface from the LVGL task. Everything about it happens with the LVGL lock held.
 */
#include <stdbool.h>
#include <stdio.h>
#include "alerts.h"
#include "app_config.h"
#include "bridge_client.h"
#include "esp_app_desc.h"
#include "esp_attr.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "imu.h"
#include "knob_board.h"
#include "knob_input.h"
#include "knob_state.h"
#include "net_wifi.h"
#include "sound.h"
#include "ui/ui.h"

static const char *TAG = "agent_knob";

#define NET_QUEUE_LENGTH  16
/* Length of the queue created by knob_input_start(). */
#define KNOB_QUEUE_LENGTH 32

typedef struct {
    enum { NET_WIFI, NET_BRIDGE, NET_HELLO, NET_STATE, NET_ALERT, NET_RESULT, NET_MOTION } type;
    union {
        struct {
            char address[16];  /* empty if disconnected */
            uint32_t retry_ms;
        } wifi;
        struct {
            bridge_status_t status;
            uint32_t retry_ms;
        } bridge;
        struct {
            char bridge[48];
            int64_t unix_seconds;
            int utc_offset_min;
        } hello;
        knob_state_t *state;
        struct {
            knob_alert_t kind;
            uint64_t request;
        } alert;
        struct {
            uint32_t response_id;
            knob_result_t code;
            char program[KNOB_PROGRAM_BYTES];
        } result;
        motion_event_t motion;
    };
} net_event_t;

static QueueHandle_t s_net_events;
static lv_indev_read_cb_t s_read_touch;

static void show_failure(esp_err_t error)
{
    ESP_LOGE(TAG, "network not started: %s", esp_err_to_name(error));
    (void)knob_board_display_lock(-1);
    ui_set_link(UI_LINK_FAILED, 0);
    knob_board_display_unlock();
}

/* ------------------------------------------------------------------ from the network tasks */

static void on_wifi(const char *address, uint32_t retry_ms)
{
    net_event_t event = { .type = NET_WIFI, .wifi.retry_ms = retry_ms };
    if (address != NULL) {
        snprintf(event.wifi.address, sizeof(event.wifi.address), "%s", address);
    }
    (void)xQueueSend(s_net_events, &event, portMAX_DELAY);
}

static void on_bridge_status(bridge_status_t status, uint32_t retry_ms)
{
    const net_event_t event = { .type = NET_BRIDGE, .bridge = { status, retry_ms } };
    (void)xQueueSend(s_net_events, &event, portMAX_DELAY);
}

static void on_bridge_hello(const char *bridge, int64_t unix_seconds, int utc_offset_min)
{
    net_event_t event = {
        .type = NET_HELLO,
        .hello = { .unix_seconds = unix_seconds, .utc_offset_min = utc_offset_min },
    };
    snprintf(event.hello.bridge, sizeof(event.hello.bridge), "%s", bridge);
    (void)xQueueSend(s_net_events, &event, portMAX_DELAY);
}

static void on_bridge_state(knob_state_t *state)
{
    const net_event_t event = { .type = NET_STATE, .state = state };
    (void)xQueueSend(s_net_events, &event, portMAX_DELAY);
}

static void on_bridge_alert(knob_alert_t alert, uint64_t request)
{
    const net_event_t event = { .type = NET_ALERT, .alert = { alert, request } };
    (void)xQueueSend(s_net_events, &event, portMAX_DELAY);
}

static void on_bridge_result(uint32_t response_id, knob_result_t result, const char *program)
{
    net_event_t event = { .type = NET_RESULT, .result = { .response_id = response_id, .code = result } };
    snprintf(event.result.program, sizeof(event.result.program), "%s", program);
    (void)xQueueSend(s_net_events, &event, portMAX_DELAY);
}

/* The connection to the bridge starts with the first network address: trying earlier would only
 * waste seconds in waits and retries. The client takes care of later drops. */
static void start_bridge(const app_config_t *config)
{
    static const bridge_client_callbacks_t CALLBACKS = {
        .on_status = on_bridge_status,
        .on_hello = on_bridge_hello,
        .on_state = on_bridge_state,
        .on_alert = on_bridge_alert,
        .on_result = on_bridge_result,
    };
    static bool s_started;
    if (s_started) {
        return;
    }
    s_started = true;
    esp_err_t ret = bridge_client_start(config->host, config->port, config->key, &CALLBACKS);
    if (ret != ESP_OK) {
        show_failure(ret);
    }
}

/* ------------------------------------------------------------------ from the IMU task */

static void on_motion(motion_event_t event)
{
    const net_event_t message = { .type = NET_MOTION, .motion = event };
    (void)xQueueSend(s_net_events, &message, portMAX_DELAY);
}

/* ------------------------------------------------------------------ interface */

static void set_brightness(int percent)
{
    (void)knob_board_display_brightness_set(percent);
}

static void save_settings(const ui_settings_t *settings)
{
    if (app_config_save_ui(settings) != ESP_OK) {
        ESP_LOGW(TAG, "preferences not saved");
    }
}

/* Between the touch controller and LVGL there is the interface's filter: LVGL sees only the
 * contacts needed to drag a text.
 *
 * The adapter reads the controller only when the controller asks for it, and in the meantime
 * repeats the last state. A long press, however, must be based on real readings: the number of
 * points, set beforehand to an impossible value, tells whether there has been one. */
static void read_touch(lv_indev_t *indev, lv_indev_data_t *data)
{
    static const uint8_t NOT_READ = 0xFF;
    static bool s_was_pressed;
    static bool s_scrolls;
    esp_lcd_touch_handle_t touch = knob_board_touch_get_handle();
    touch->data.points = NOT_READ;
    s_read_touch(indev, data);
    const uint8_t points = touch->data.points;
    const bool pressed = data->state == LV_INDEV_STATE_PRESSED;
    if (points != NOT_READ) {
        s_scrolls = ui_touch(points > 1 ? 2 : points, data->point.x, data->point.y);
    } else if (s_was_pressed && !pressed) {
        /* A failed reading, which the adapter reports as "released": the finger may still be
         * there. */
        ui_touch_lost();
        s_scrolls = false;
    }
    s_was_pressed = pressed;
    if (!s_scrolls) {
        data->state = LV_INDEV_STATE_RELEASED;
    }
}

/* If the panel doesn't answer, for example because its cable is not connected, its driver
 * (esp_lcd_co5300 2.0.2) crashes while cleaning up. After two attempts the board stays still, instead
 * of restarting forever and writing a coredump every time. Turning it off and on tries again. */
static RTC_NOINIT_ATTR uint32_t s_display_attempts;

static bool display_keeps_crashing(void)
{
    if (esp_reset_reason() != ESP_RST_PANIC) {
        s_display_attempts = 0;
    }
    return ++s_display_attempts > 2;
}

static bool start_interface(void)
{
    static const ui_platform_t PLATFORM = {
        .set_brightness = set_brightness,
        .set_volume = sound_set_volume,
        .save_settings = save_settings,
        .respond = bridge_client_respond,
    };
    knob_board_display_config_t display_cfg = {
        .adapter_config = ESP_LV_ADAPTER_DEFAULT_CONFIG(),
        .rotation = ESP_LV_ADAPTER_ROTATE_0,
        .tear_avoid_mode = ESP_LV_ADAPTER_TEAR_AVOID_MODE_TRIPLE_PARTIAL,
        .enable_touch = true,
    };
    /* The screens are composed in the LVGL task: snprintf and text measurements need space. */
    display_cfg.adapter_config.task_stack_size = 16 * 1024;
    if (display_keeps_crashing()) {
        return false;
    }
    lv_display_t *display = knob_board_display_start(&display_cfg);
    s_display_attempts = 0;
    if (display == NULL || !knob_board_display_lock(-1)) {
        return false;
    }
    ui_settings_t settings;
    app_config_load_ui(&settings);
    ui_create(display, &PLATFORM, &settings);
    lv_indev_t *indev = knob_board_display_get_input();
    s_read_touch = lv_indev_get_read_cb(indev);
    lv_indev_set_read_cb(indev, read_touch);
    knob_board_display_unlock();
    return true;
}

static void handle_knob(knob_evt_t event)
{
    switch (event) {
    case KNOB_EVT_CW:
        ui_knob(1);
        break;
    case KNOB_EVT_CCW:
        ui_knob(-1);
        break;
    case KNOB_EVT_BUTTON:
        ui_button(false);
        break;
    case KNOB_EVT_BUTTON_LONG:
        ui_button(true);
        break;
    }
}

static void handle_net(const net_event_t *event, ui_info_t *info)
{
    static const ui_link_t LINKS[] = {
        [BRIDGE_CONNECTING] = UI_LINK_BRIDGE,
        [BRIDGE_CONNECTED] = UI_LINK_OK,
        [BRIDGE_BAD_KEY] = UI_LINK_BAD_KEY,
        [BRIDGE_BAD_PROTOCOL] = UI_LINK_BAD_PROTOCOL,
    };
    switch (event->type) {
    case NET_WIFI:
        snprintf(info->address, sizeof(info->address), "%s", event->wifi.address);
        ui_set_info(info);
        ui_set_link(event->wifi.address[0] != '\0' ? UI_LINK_BRIDGE : UI_LINK_WIFI, event->wifi.retry_ms);
        break;
    case NET_BRIDGE:
        /* Without Wi-Fi the bridge can't respond: the real cause stays in view. */
        if (info->address[0] != '\0') {
            ui_set_link(LINKS[event->bridge.status], event->bridge.retry_ms);
        }
        break;
    case NET_HELLO:
        snprintf(info->bridge, sizeof(info->bridge), "%s", event->hello.bridge);
        ui_set_info(info);
        ui_set_clock(event->hello.unix_seconds, event->hello.utc_offset_min);
        break;
    case NET_STATE:
        ESP_LOGI(TAG, "state: %u threads, %u waiting (free internal RAM: %u KB)",
                 (unsigned)event->state->thread_count, (unsigned)event->state->waiting_count,
                 (unsigned)(heap_caps_get_free_size(MALLOC_CAP_INTERNAL) / 1024));
        ui_set_state(event->state);
        break;
    case NET_ALERT:
        ESP_LOGI(TAG, "alert %d", event->alert.kind);
        ui_alert(event->alert.kind, event->alert.request);
        break;
    case NET_RESULT:
        ESP_LOGI(TAG, "outcome of answer %u: %d", (unsigned)event->result.response_id, event->result.code);
        ui_result(event->result.response_id, event->result.code, event->result.program);
        break;
    case NET_MOTION:
        ui_motion(event->motion);
        break;
    }
}

void app_main(void)
{
    ESP_ERROR_CHECK(knob_board_prepare());

    /* Not on the stack: a crash prints it on the serial port and saves it in the coredump. */
    static app_config_t config;
    bool configured;
    ESP_ERROR_CHECK(app_config_load(&config, &configured));
    if (!start_interface()) {
        ESP_LOGE(TAG, "display/touch startup failed: check the display cable");
        return;
    }
    QueueHandle_t knob_events;
    ESP_ERROR_CHECK(knob_input_start(&knob_events));
    if (sound_start() != ESP_OK) {
        ESP_LOGW(TAG, "audio not available: alerts will only be visual and by vibration");
    }

    s_net_events = xQueueCreate(NET_QUEUE_LENGTH, sizeof(net_event_t));
    QueueSetHandle_t events = xQueueCreateSet(NET_QUEUE_LENGTH + KNOB_QUEUE_LENGTH);
    ESP_ERROR_CHECK(s_net_events && events ? ESP_OK : ESP_ERR_NO_MEM);
    /* A queue can join the set only if it is empty: the knob may have already moved. */
    while (xQueueAddToSet(knob_events, events) != pdPASS) {
        (void)xQueueReset(knob_events);
    }
    ESP_ERROR_CHECK(xQueueAddToSet(s_net_events, events) == pdPASS ? ESP_OK : ESP_FAIL);

    ui_info_t info = { 0 };
    snprintf(info.firmware, sizeof(info.firmware), "%s", esp_app_get_description()->version);
    snprintf(info.ssid, sizeof(info.ssid), "%s", config.ssid);
    (void)knob_board_display_lock(-1);
    ui_set_info(&info);
    ui_set_link(configured ? UI_LINK_WIFI : UI_LINK_UNCONFIGURED, 0);
    knob_board_display_unlock();

    if (imu_start(on_motion) != ESP_OK) {
        ESP_LOGW(TAG, "accelerometer not available: no gestures with the board");
    }
    ESP_ERROR_CHECK(app_config_start_provisioning());
    if (!configured) {
        ESP_LOGW(TAG, "board to be set up: run tools/provision.py from the computer");
    } else {
        esp_err_t ret = net_wifi_start(config.ssid, config.password, on_wifi);
        if (ret != ESP_OK) {
            show_failure(ret);
        }
    }

    while (true) {
        QueueSetMemberHandle_t ready = xQueueSelectFromSet(events, portMAX_DELAY);
        knob_evt_t knob_event;
        net_event_t net_event;
        const bool from_knob = ready == knob_events && xQueueReceive(knob_events, &knob_event, 0) == pdTRUE;
        const bool from_net = ready == s_net_events && xQueueReceive(s_net_events, &net_event, 0) == pdTRUE;
        if (!from_knob && !from_net) {
            continue;
        }
        (void)knob_board_display_lock(-1);
        if (from_knob) {
            handle_knob(knob_event);
        } else {
            handle_net(&net_event, &info);
        }
        knob_board_display_unlock();
        if (from_net && net_event.type == NET_WIFI && info.address[0] != '\0') {
            start_bridge(&config);
        }
    }
}
