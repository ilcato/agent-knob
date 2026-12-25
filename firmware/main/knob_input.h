/*
 * Knob (two switches, CW/CCW), PWR and BOOT buttons and haptic motor.
 * Reusable module: copy it into other apps.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"

typedef enum {
    KNOB_EVT_CW,    /* one clockwise detent */
    KNOB_EVT_CCW,   /* one counterclockwise detent */
    /* PWR, the only button within reach with the case closed, or BOOT, which sits in a pinhole. */
    KNOB_EVT_BUTTON,       /* pressed and released */
    KNOB_EVT_BUTTON_LONG,  /* held down for 1.5 s; the release generates nothing else */
} knob_evt_t;

/* Starts the reading (1 kHz with debounce) and prepares the haptic motor.
 * The knob_evt_t events arrive on *queue. Requires knob_board_prepare(). */
esp_err_t knob_input_start(QueueHandle_t *queue);

/* Vibration pattern, non-blocking: durations in ms that alternate on and off, starting
 * with on (e.g. {60, 90, 60}: two pulses). Below ~40 ms a pulse can hardly be felt.
 * pattern must stay valid (static const). A new pattern replaces the one in progress. */
void knob_haptic_play(const uint16_t *pattern, size_t count);

/* true while the motor is spinning, even just by inertia after it has been turned off. */
bool knob_haptic_is_active(void);
