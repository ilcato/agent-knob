/*
 * The knob's interface (docs/ui-design.md).
 *
 * A single state machine. All the functions must be called with the LVGL lock held: this way the
 * events of the knob, the bridge and the touch go through one at a time.
 * It doesn't depend on the board: firmware/sim draws it on the computer.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "knob_response.h"
#include "knob_state.h"
#include "lvgl.h"
#include "motion.h"

typedef struct {
    uint8_t volume;      /* 0-5 */
    uint8_t brightness;  /* 1-5 */
    bool always_on;
    bool night;          /* Quiet hours */
    uint8_t night_from;  /* in half hours from midnight, 0-47 */
    uint8_t night_to;
} ui_settings_t;

#define UI_SETTINGS_DEFAULT \
    { .volume = 3, .brightness = 4, .always_on = true, .night = false, .night_from = 44, .night_to = 14 }

/* What the interface asks of the board. Sounds go through alerts_play(). */
typedef struct {
    void (*set_brightness)(int percent);  /* 0 = screen off */
    void (*set_volume)(int percent);
    void (*save_settings)(const ui_settings_t *settings);
    /* Sends an answer or a stop, only once and without blocking. false if it was not sent. */
    bool (*respond)(const knob_response_t *response);
} ui_platform_t;

typedef enum {
    UI_LINK_UNCONFIGURED,  /* the network settings are missing */
    UI_LINK_FAILED,        /* the board's network doesn't start */
    UI_LINK_WIFI,          /* looking for the Wi-Fi */
    UI_LINK_BRIDGE,        /* Wi-Fi present, looking for the bridge */
    UI_LINK_BAD_KEY,
    UI_LINK_BAD_PROTOCOL,
    UI_LINK_OK,
} ui_link_t;

/* Texts of About and of the connection screens. The strings are copied. */
typedef struct {
    char firmware[32];  /* as long as the version in esp_app_desc_t */
    char ssid[33];
    char address[16];
    char bridge[48];
} ui_info_t;

void ui_create(lv_display_t *display, const ui_platform_t *platform, const ui_settings_t *settings);
void ui_set_info(const ui_info_t *info);

/* direction: 1 clockwise, -1 counterclockwise. */
void ui_knob(int direction);
/* The side button; long_press: held down for 1.5 s. */
void ui_button(bool long_press);
/* A gesture made with the board. */
void ui_motion(motion_event_t event);
/* A touch sample; points = 0 when the screen is clear. Returns true if the contact
 * is valid and LVGL can use it to scroll the text. */
bool ui_touch(int points, int x, int y);

/* The touch didn't respond: nobody knows whether the finger is still there. The contact in progress
 * no longer counts, and another can begin only after a ui_touch() with points = 0 actually read. */
void ui_touch_lost(void);

/* retry_ms: how long until the next attempt, 0 if not known. */
void ui_set_link(ui_link_t link, uint32_t retry_ms);
void ui_set_clock(int64_t unix_seconds, int utc_offset_min);
/* The interface becomes the owner of the state and frees it with knob_state_free(). */
void ui_set_state(knob_state_t *state);
/* request is the fingerprint of the request (knob_id_hash), 0 for "done" and "error". */
void ui_alert(knob_alert_t alert, uint64_t request);
/* The outcome of an answer sent with respond(). program: the program that is not responding, with
 * KNOB_RESULT_OFFLINE; empty if not known. */
void ui_result(uint32_t response_id, knob_result_t result, const char *program);
