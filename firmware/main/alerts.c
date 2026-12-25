#include "alerts.h"

#include <stdint.h>
#include "knob_input.h"
#include "sound.h"

#define SOUND(level, ...) \
    .notes = (const sound_note_t[]) { __VA_ARGS__ }, \
    .note_count = sizeof((const sound_note_t[]) { __VA_ARGS__ }) / sizeof(sound_note_t), \
    .sound_level = level
#define HAPTIC(...) \
    .haptic = (const uint16_t[]) { __VA_ARGS__ }, \
    .haptic_count = sizeof((const uint16_t[]) { __VA_ARGS__ }) / sizeof(uint16_t)

static const struct {
    const sound_note_t *notes;
    size_t note_count;
    int sound_level;
    const uint16_t *haptic;
    size_t haptic_count;
} CUES[CUE_COUNT] = {
    [CUE_DETENT] = { HAPTIC(60) },
    [CUE_WALL] = { HAPTIC(90) },
    [CUE_DOUBLE] = { HAPTIC(70, 90, 70) },
    [CUE_APPROVAL] = { SOUND(100, { 659, 150 }, { 880, 330 }), HAPTIC(70, 80, 70) },
    [CUE_QUESTION] = { SOUND(100, { 880, 110 }, { 740, 110 }, { 988, 340 }), HAPTIC(250) },
    [CUE_DONE] = { SOUND(80, { 1175, 520 }), HAPTIC(80) },
    [CUE_ERROR] = { SOUND(100, { 587, 150 }, { 440, 380 }), HAPTIC(80, 90, 80, 90, 80) },
    [CUE_QUEUED] = { SOUND(40, { 880, 90 }), HAPTIC(70) },
    [CUE_BRIDGE_LOST] = { SOUND(50, { 880, 150 }, { 659, 330 }), HAPTIC(90) },
    [CUE_VOLUME_TEST] = { SOUND(100, { 880, 120 }) },
    [CUE_HOLD] = { HAPTIC(75) },
    [CUE_HOLD_DONE] = { HAPTIC(150) },
    [CUE_SENT] = { HAPTIC(110) },
    [CUE_NOT_SENT] = { SOUND(80, { 440, 110 }, { 0, 60 }, { 440, 200 }), HAPTIC(120, 100, 120) },
};

void alerts_play(cue_t cue, int level_percent)
{
    if (cue >= CUE_COUNT) {
        return;
    }
    if (CUES[cue].note_count > 0) {
        sound_play(CUES[cue].notes, CUES[cue].note_count, CUES[cue].sound_level * level_percent / 100);
    }
    if (CUES[cue].haptic_count > 0) {
        knob_haptic_play(CUES[cue].haptic, CUES[cue].haptic_count);
    }
}
