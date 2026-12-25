/*
 * Texts: measuring, visible cut with "…" and layout on a line or in a block.
 * The vertical positions are the centers of the lines, as in docs/ui-design.md.
 */
#pragma once

#include <stddef.h>
#include "ui_theme.h"

/* The longest text in the protocol (4000 characters), with the added line breaks. */
#define UI_BLOCK_MAX_BYTES (4000 * 4 + 1024)

typedef struct {
    const ui_font_t *font;
    lv_color_t color;
    const char *text;
    int16_t letter_space;
    int16_t gap;        /* space after this piece */
    int16_t max_width;  /* 0 = no cut */
} ui_piece_t;

int32_t ui_text_width(const ui_font_t *font, const char *text, int32_t letter_space);

/* Copies text to out, cut at the end or in the middle so that it fits in width. */
void ui_text_fit(const ui_font_t *font, const char *text, int32_t width, char *out, size_t size);
void ui_text_fit_middle(const ui_font_t *font, const char *text, int32_t width, char *out, size_t size);

/* Shortens a folder by removing whole names from the middle: "~/projects/webapp/…/identity/". */
void ui_text_fit_folder(const ui_font_t *font, const char *folder, int32_t width, char *out, size_t size);

/* Wraps into at most max_lines lines separated by '\n'. *fits says whether everything fit;
 * otherwise the last line ends with "…". Returns the number of lines. */
int ui_text_wrap(const ui_font_t *font, const char *text, int32_t width, int max_lines, char *out,
                 size_t size, bool *fits);

/* Pieces side by side, centered together on x. */
void ui_row(lv_obj_t *parent, int32_t x, int32_t y, const ui_piece_t *pieces, size_t count);
/* A single text, centered, cut at max_width (0 = no cut). */
void ui_line(lv_obj_t *parent, int32_t y, const ui_font_t *font, lv_color_t color, const char *text,
             int32_t max_width);
/* A label in uppercase, with wide spacing. */
void ui_caption(lv_obj_t *parent, int32_t y, const char *icon, const char *text, lv_color_t color);

/* Lines already composed by ui_text_wrap, with the first line centered on first_y. align is
 * LV_TEXT_ALIGN_CENTER (x is the center) or LV_TEXT_ALIGN_LEFT (x is the left edge). The invisible
 * characters, which the bridge writes as <U+202E>, appear in amber. */
void ui_block(lv_obj_t *parent, int32_t x, int32_t first_y, const ui_font_t *font, lv_color_t color,
              const char *lines, lv_text_align_t align);

/* Width of the longest line. */
int32_t ui_block_width(const ui_font_t *font, const char *lines);
