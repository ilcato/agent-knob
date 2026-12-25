/*
 * The ring on the edge of the screen: a single object that knows its segments and draws them.
 * Angles start at twelve o'clock and grow clockwise; the radii are the mean ones.
 */
#pragma once

#include "ui_theme.h"

#define UI_CENTER       233
#define UI_RING_RADIUS  219
#define UI_RING_WIDTH   16
#define UI_FOCUS_RADIUS 216
#define UI_FOCUS_WIDTH  22

/* It is filled from scratch for every screen, then ui_ring_show() redraws only if it changed. */
void ui_ring_create(lv_obj_t *parent);
void ui_ring_clear(void);
void ui_ring_arc(float from, float to, int radius, int width, lv_color_t color);
/* A segment that swings between the two colors. */
void ui_ring_breathing(float from, float to, int radius, int width, lv_color_t full, lv_color_t dim);
/* A dashed segment; the ends are straight. */
void ui_ring_dashed(float from, float to, int radius, int width, lv_color_t color, float on, float off);
/* The rest dot at twelve o'clock. */
void ui_ring_dot(lv_color_t color);
/* The inner triangle that points to the chosen segment. */
void ui_ring_pointer(float angle, lv_color_t color);
void ui_ring_show(void);

/* The long press arc, which covers the ring: fraction goes from 0 to 1. */
void ui_ring_hold(float fraction, lv_color_t full, lv_color_t dim);
/* Removes the arc: at once, or by making it go back. */
void ui_ring_hold_end(bool animated);

/* Advances the breathing; phase goes from 0 to 1. Redraws only the segments that breathe. */
void ui_ring_breathe(float phase);
