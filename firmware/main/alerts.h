/*
 * The knob's signals: sound and vibration from docs/ui-design.md, section 8.
 */
#pragma once

typedef enum {
    CUE_DETENT,        /* detent that changes the selection */
    CUE_WALL,          /* end of range or gesture with no effect */
    CUE_DOUBLE,        /* already answered elsewhere; detent onto an option with a warning */
    CUE_APPROVAL,
    CUE_QUESTION,
    CUE_DONE,
    CUE_ERROR,
    CUE_QUEUED,        /* a request arrives while you are using the knob */
    CUE_BRIDGE_LOST,
    CUE_VOLUME_TEST,
    CUE_HOLD,          /* the long press advances */
    CUE_HOLD_DONE,
    CUE_SENT,          /* the bridge has confirmed the answer */
    CUE_NOT_SENT,
    CUE_COUNT,
} cue_t;

/* level_percent lowers the sound relative to its normal level (100). */
void alerts_play(cue_t cue, int level_percent);
