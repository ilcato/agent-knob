#include "ui_ring.h"

#include <math.h>
#include <string.h>

#define MAX_ARCS        96
#define HOLD_RETURN_MS  200

typedef struct {
    int16_t from;  /* LVGL degrees: 0 on the right, clockwise */
    int16_t to;
    uint8_t width;
    uint8_t outer_radius;
    bool rounded;
    bool breathing;
    lv_color_t color;
    lv_color_t dim;
} arc_t;

typedef struct {
    arc_t arcs[MAX_ARCS];
    int count;
    bool has_dot;
    bool has_pointer;
    lv_color_t dot;
    lv_color_t pointer;
    float pointer_angle;
} ring_t;

static lv_obj_t *s_object;
static ring_t s_next;
static ring_t s_shown;
static uint8_t s_breath = 255;
static int s_hold = -1;  /* degrees covered by the long press arc; -1 if absent */
static lv_color_t s_hold_full;
static lv_color_t s_hold_dim;

static void polar(float radius, float angle, lv_point_precise_t *out)
{
    float radians = angle * (float)M_PI / 180.0f;
    out->x = (lv_value_precise_t)lroundf(UI_CENTER + radius * sinf(radians));
    out->y = (lv_value_precise_t)lroundf(UI_CENTER - radius * cosf(radians));
}

static void draw_hold(lv_layer_t *layer)
{
    lv_draw_arc_dsc_t dsc;
    lv_draw_arc_dsc_init(&dsc);
    dsc.center.x = UI_CENTER;
    dsc.center.y = UI_CENTER;
    dsc.radius = UI_FOCUS_RADIUS + UI_FOCUS_WIDTH / 2;
    dsc.width = UI_FOCUS_WIDTH;
    dsc.start_angle = 0;
    dsc.end_angle = 360;
    dsc.color = s_hold_dim;
    lv_draw_arc(layer, &dsc);
    if (s_hold > 0) {
        dsc.start_angle = 270;
        dsc.end_angle = s_hold >= 360 ? 630 : (270 + s_hold) % 360;
        dsc.color = s_hold_full;
        lv_draw_arc(layer, &dsc);
    }
}

static void draw_cb(lv_event_t *event)
{
    lv_layer_t *layer = lv_event_get_layer(event);
    if (s_hold >= 0) {
        draw_hold(layer);
        return;
    }
    for (int i = 0; i < s_shown.count; ++i) {
        const arc_t *arc = &s_shown.arcs[i];
        lv_draw_arc_dsc_t dsc;
        lv_draw_arc_dsc_init(&dsc);
        dsc.center.x = UI_CENTER;
        dsc.center.y = UI_CENTER;
        dsc.radius = arc->outer_radius;
        dsc.width = arc->width;
        dsc.start_angle = arc->from;
        dsc.end_angle = arc->to;
        dsc.rounded = arc->rounded;
        dsc.color = arc->breathing ? lv_color_mix(arc->color, arc->dim, s_breath) : arc->color;
        lv_draw_arc(layer, &dsc);
    }
    if (s_shown.has_dot) {
        lv_draw_rect_dsc_t dsc;
        lv_draw_rect_dsc_init(&dsc);
        dsc.bg_color = s_shown.dot;
        dsc.radius = LV_RADIUS_CIRCLE;
        const int y = UI_CENTER - UI_RING_RADIUS;
        const lv_area_t area = { UI_CENTER - 5, y - 5, UI_CENTER + 5, y + 5 };
        lv_draw_rect(layer, &dsc, &area);
    }
    if (s_shown.has_pointer) {
        lv_draw_triangle_dsc_t dsc;
        lv_draw_triangle_dsc_init(&dsc);
        dsc.color = s_shown.pointer;
        dsc.opa = LV_OPA_COVER;
        polar(200, s_shown.pointer_angle, &dsc.p[0]);
        polar(188, s_shown.pointer_angle - 2.6f, &dsc.p[1]);
        polar(188, s_shown.pointer_angle + 2.6f, &dsc.p[2]);
        lv_draw_triangle(layer, &dsc);
    }
}

void ui_ring_create(lv_obj_t *parent)
{
    s_object = lv_obj_create(parent);
    lv_obj_remove_style_all(s_object);
    lv_obj_set_size(s_object, LV_PCT(100), LV_PCT(100));
    lv_obj_remove_flag(s_object, LV_OBJ_FLAG_CLICKABLE | LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_event_cb(s_object, draw_cb, LV_EVENT_DRAW_MAIN, NULL);
}

void ui_ring_clear(void)
{
    /* memset on the padding bytes too: the comparison in ui_ring_show uses memcmp. */
    memset(&s_next, 0, sizeof(s_next));
}

static arc_t *add(float from, float to, int radius, int width, lv_color_t color)
{
    if (s_next.count == MAX_ARCS || to <= from) {
        return NULL;
    }
    arc_t *arc = &s_next.arcs[s_next.count++];
    int start = (int)lroundf(from);
    int end = (int)lroundf(to);
    bool full = end - start >= 360;
    arc->from = (int16_t)(full ? 0 : (start + 270) % 360);
    arc->to = (int16_t)(full ? 360 : (end + 270) % 360);
    arc->width = (uint8_t)width;
    arc->outer_radius = (uint8_t)(radius + width / 2);
    arc->rounded = !full;
    arc->color = color;
    return arc;
}

void ui_ring_arc(float from, float to, int radius, int width, lv_color_t color)
{
    (void)add(from, to, radius, width, color);
}

void ui_ring_breathing(float from, float to, int radius, int width, lv_color_t full, lv_color_t dim)
{
    arc_t *arc = add(from, to, radius, width, full);
    if (arc != NULL) {
        arc->breathing = true;
        arc->dim = dim;
    }
}

void ui_ring_dashed(float from, float to, int radius, int width, lv_color_t color, float on, float off)
{
    for (float at = from; at + on <= to + 0.01f; at += on + off) {
        arc_t *arc = add(at, at + on, radius, width, color);
        if (arc != NULL) {
            arc->rounded = false;
        }
    }
}

void ui_ring_dot(lv_color_t color)
{
    s_next.has_dot = true;
    s_next.dot = color;
}

void ui_ring_pointer(float angle, lv_color_t color)
{
    s_next.has_pointer = true;
    s_next.pointer = color;
    s_next.pointer_angle = angle;
}

void ui_ring_show(void)
{
    if (memcmp(&s_next, &s_shown, sizeof(s_next)) != 0) {
        s_shown = s_next;
        lv_obj_invalidate(s_object);
    }
}

void ui_ring_breathe(float phase)
{
    uint8_t breath = (uint8_t)lroundf(127.5f + 127.5f * cosf(phase * 2.0f * (float)M_PI));
    if (breath == s_breath) {
        return;
    }
    s_breath = breath;
    for (int i = 0; i < s_shown.count; ++i) {
        const arc_t *arc = &s_shown.arcs[i];
        if (arc->breathing) {
            lv_area_t area;
            lv_draw_arc_get_area(UI_CENTER, UI_CENTER, arc->outer_radius, arc->from, arc->to, arc->width,
                                 arc->rounded, &area);
            lv_obj_invalidate_area(s_object, &area);
        }
    }
}

static void set_hold(int degrees)
{
    if (degrees == s_hold) {
        return;
    }
    if (s_hold < 0 || degrees < 0) {
        lv_obj_invalidate(s_object);
    } else {
        /* Only the stretch of arc that changes. */
        const int from = LV_MIN(s_hold, degrees);
        const int to = LV_MAX(s_hold, degrees);
        lv_area_t area;
        lv_draw_arc_get_area(UI_CENTER, UI_CENTER, UI_FOCUS_RADIUS + UI_FOCUS_WIDTH / 2, (270 + from) % 360,
                             (270 + to) % 360, UI_FOCUS_WIDTH, false, &area);
        lv_area_increase(&area, 4, 4);
        lv_obj_invalidate_area(s_object, &area);
    }
    s_hold = degrees;
}

static void hold_return_cb(void *unused, int32_t degrees)
{
    (void)unused;
    set_hold(degrees > 0 ? (int)degrees : -1);
}

void ui_ring_hold(float fraction, lv_color_t full, lv_color_t dim)
{
    lv_anim_delete(&s_hold, hold_return_cb);
    s_hold_full = full;
    s_hold_dim = dim;
    set_hold((int)lroundf(360.0f * (fraction < 0 ? 0 : fraction > 1 ? 1 : fraction)));
}

void ui_ring_hold_end(bool animated)
{
    lv_anim_delete(&s_hold, hold_return_cb);
    if (!animated || s_hold <= 0) {
        set_hold(-1);
        return;
    }
    lv_anim_t anim;
    lv_anim_init(&anim);
    lv_anim_set_var(&anim, &s_hold);
    lv_anim_set_exec_cb(&anim, hold_return_cb);
    lv_anim_set_values(&anim, s_hold, 0);
    lv_anim_set_duration(&anim, HOLD_RETURN_MS);
    lv_anim_set_path_cb(&anim, lv_anim_path_ease_in);
    lv_anim_start(&anim);
}
