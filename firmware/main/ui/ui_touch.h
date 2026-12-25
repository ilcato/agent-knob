/*
 * The touch filter: a single place with all the protections of docs/ui-design.md, section 7
 * (rules 3-8 and 10), which turns the touch samples into taps, swipes and presses.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef enum {
    UI_TOUCH_NONE,
    UI_TOUCH_DOWN,  /* a valid contact has just begun */
    UI_TOUCH_TAP,
    UI_TOUCH_LONG,  /* still like a tap, but it lasted longer: it confirms nothing */
    UI_TOUCH_HELD,  /* long press completed: ui.c recognizes it with ui_touch_held() */
    UI_TOUCH_SWIPE_LEFT,
    UI_TOUCH_SWIPE_RIGHT,
    UI_TOUCH_SWIPE_UP,
    UI_TOUCH_SWIPE_DOWN,
} ui_touch_event_t;

typedef struct {
    ui_touch_event_t type;
    int x;  /* where the contact began */
    int y;
} ui_touch_result_t;

/* A touch sample: points is the number of fingers, 0 if the screen is clear. */
ui_touch_result_t ui_touch_sample(int points, int x, int y, int64_t now);

/* For how many milliseconds the finger has been still on the screen; -1 if it isn't there, if it
 * has moved too much for a long press or if the touch has stopped reporting it: an unconfirmed
 * contact doesn't count. */
int ui_touch_held(int64_t now);

/* true if there is a valid contact in progress: only then can LVGL see it. */
bool ui_touch_is_active(void);

/* Ignores the contacts begun before now + ms, including the one in progress. */
void ui_touch_block(int64_t now, int ms);
