#include "ui_touch.h"

#include <stdlib.h>

#define CENTER          233
#define DEAD_RADIUS     204
#define TAP_MIN_MS      30
#define TAP_MAX_MS      700
#define TAP_MAX_MOVE    16
#define HOLD_MAX_MOVE   24
/* Between two samples of the same contact: beyond this, the finger may have lifted and returned. */
#define HOLD_MAX_GAP_MS 200
#define SWIPE_MIN_MOVE  60
#define SWIPE_MAX_MS    400

static enum { IDLE, TRACKING, IGNORED } s_phase;
static int s_start_x, s_start_y, s_last_x, s_last_y;
static int s_max_move;
static int64_t s_started;
static int64_t s_last_sample;
static int64_t s_max_gap;
static int64_t s_blocked_until;

static ui_touch_event_t classify(int64_t duration)
{
    const int dx = s_last_x - s_start_x;
    const int dy = s_last_y - s_start_y;
    if (s_max_move < TAP_MAX_MOVE) {
        return duration < TAP_MIN_MS ? UI_TOUCH_NONE : duration <= TAP_MAX_MS ? UI_TOUCH_TAP : UI_TOUCH_LONG;
    }
    if (duration >= SWIPE_MAX_MS) {
        return UI_TOUCH_NONE;
    }
    if (abs(dx) >= SWIPE_MIN_MOVE && abs(dx) > abs(dy)) {
        return dx > 0 ? UI_TOUCH_SWIPE_RIGHT : UI_TOUCH_SWIPE_LEFT;
    }
    if (abs(dy) >= SWIPE_MIN_MOVE) {
        return dy > 0 ? UI_TOUCH_SWIPE_DOWN : UI_TOUCH_SWIPE_UP;
    }
    return UI_TOUCH_NONE;
}

ui_touch_result_t ui_touch_sample(int points, int x, int y, int64_t now)
{
    ui_touch_result_t result = { UI_TOUCH_NONE, s_start_x, s_start_y };
    if (points == 0) {
        if (s_phase == TRACKING) {
            result.type = classify(now - s_started);
        }
        s_phase = IDLE;
        return result;
    }
    if (s_phase == IDLE) {
        const int dx = x - CENTER;
        const int dy = y - CENTER;
        const bool on_rim = dx * dx + dy * dy > DEAD_RADIUS * DEAD_RADIUS;
        s_start_x = s_last_x = x;
        s_start_y = s_last_y = y;
        s_max_move = 0;
        s_started = s_last_sample = now;
        s_max_gap = 0;
        s_phase = points > 1 || on_rim || now < s_blocked_until ? IGNORED : TRACKING;
        if (s_phase == TRACKING) {
            result = (ui_touch_result_t) { UI_TOUCH_DOWN, x, y };
        }
        return result;
    }
    if (points > 1) {
        s_phase = IGNORED;
    }
    s_last_x = x;
    s_last_y = y;
    s_max_gap = now - s_last_sample > s_max_gap ? now - s_last_sample : s_max_gap;
    s_last_sample = now;
    const int move = abs(x - s_start_x) > abs(y - s_start_y) ? abs(x - s_start_x) : abs(y - s_start_y);
    s_max_move = move > s_max_move ? move : s_max_move;
    return result;
}

int ui_touch_held(int64_t now)
{
    const bool steady = s_max_move < HOLD_MAX_MOVE && s_max_gap <= HOLD_MAX_GAP_MS &&
                        now - s_last_sample <= HOLD_MAX_GAP_MS;
    return s_phase == TRACKING && steady ? (int)(now - s_started) : -1;
}

bool ui_touch_is_active(void)
{
    return s_phase == TRACKING;
}

void ui_touch_block(int64_t now, int ms)
{
    if (now + ms > s_blocked_until) {
        s_blocked_until = now + ms;
    }
    if (s_phase == TRACKING) {
        s_phase = IGNORED;
    }
}
