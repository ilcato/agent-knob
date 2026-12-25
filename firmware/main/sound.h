/*
 * Short sounds generated on the board (ES8389 codec and speaker), played in a task.
 */
#pragma once

#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"

typedef struct {
    uint16_t hz;  /* 0 = pause */
    uint16_t ms;
} sound_note_t;

/* Prepares the codec and starts the task. Requires knob_board_prepare(). */
esp_err_t sound_start(void);

/* Queues a sequence and returns at once. level_percent is the amplitude relative to the maximum, at
 * the same volume. notes must stay valid (typically static const).
 * If a sound is already playing, the new one starts at the end; any further ones are lost. */
void sound_play(const sound_note_t *notes, size_t count, int level_percent);

/* Volume from 0 to 100, valid from the next sound. */
void sound_set_volume(int percent);
