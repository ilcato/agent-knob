/*
 * Client of the bridge: encrypted WebSocket with greeting, reconnection, reading of the state and
 * sending of the answers.
 * Protocol: docs/protocol.md.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"
#include "knob_response.h"
#include "knob_state.h"

typedef enum {
    BRIDGE_CONNECTING,    /* connecting, or waiting to retry */
    BRIDGE_CONNECTED,     /* encrypted, and the bridge has answered the greeting */
    BRIDGE_BAD_KEY,       /* whoever answers has a different key: the board must be set up again */
    BRIDGE_BAD_PROTOCOL,  /* different versions: the firmware or the bridge must be updated */
} bridge_status_t;

/* Called from the WebSocket task: they must only forward to a queue. */
typedef struct {
    /* retry_ms: how long until the next attempt, 0 if connected. */
    void (*on_status)(bridge_status_t status, uint32_t retry_ms);
    /* The bridge's greeting, at the start and then hourly: its name and the computer's time. */
    void (*on_hello)(const char *bridge, int64_t unix_seconds, int utc_offset_min);
    /* Whoever receives the state becomes its owner and frees it with knob_state_free(). */
    void (*on_state)(knob_state_t *state);
    /* request is the fingerprint (knob_id_hash) of the request, 0 if the alert has none. */
    void (*on_alert)(knob_alert_t alert, uint64_t request);
    /* The outcome of the answer response_id. */
    void (*on_result)(uint32_t response_id, knob_result_t result, const char *program);
} bridge_client_callbacks_t;

/* Starts the client. It can be called before the Wi-Fi is connected. */
esp_err_t bridge_client_start(const char *host, uint16_t port, const char *key,
                              const bridge_client_callbacks_t *callbacks);

/* Sends an answer, only once and only on the current connection: if it drops first, the answer
 * is discarded. Doesn't block. false if there is no connected bridge: nothing has been sent. */
bool bridge_client_respond(const knob_response_t *response);
