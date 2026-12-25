/* Colors and fonts from docs/ui-design.md, section 3. */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "fonts/ui_icons.h"
#include "lvgl.h"

#define UI_BLACK      lv_color_hex(0x000000)
#define UI_T1         lv_color_hex(0xF5F2EC)
#define UI_T2         lv_color_hex(0xB4AFA6)
#define UI_T3         lv_color_hex(0x7C7870)
#define UI_TRACK      lv_color_hex(0x2A2826)
#define UI_LINE       lv_color_hex(0x4A4640)
#define UI_PANEL      lv_color_hex(0x161513)
#define UI_PILL       lv_color_hex(0x0C0C0B)
#define UI_CLOCK_DIM  lv_color_hex(0x6E6A63)
#define UI_AMBER      lv_color_hex(0xFFB020)
#define UI_AMBER_DIM  lv_color_hex(0x7A540F)
#define UI_HOLD_TRACK lv_color_hex(0x432E08)
#define UI_BLUE       lv_color_hex(0x4DA3FF)
#define UI_BLUE_DIM   lv_color_hex(0x2C629C)
#define UI_GREEN      lv_color_hex(0x34D8A0)
#define UI_GREEN_DIM  lv_color_hex(0x1A6B4F)
#define UI_RED        lv_color_hex(0xFF5A4F)
#define UI_RED_DIM    lv_color_hex(0x963630)
#define UI_VIOLET     lv_color_hex(0xB48CFF)
#define UI_VIOLET_DIM lv_color_hex(0x6A54A0)
#define UI_GRAY       lv_color_hex(0x8A867E)
#define UI_GRAY_DIM   lv_color_hex(0x4A4640)

typedef struct {
    const lv_font_t *font;
    int16_t size;         /* font size in px */
    int16_t line_height;  /* line height from the design */
    /* Distance between a line's optical center and the baseline, in hundredths of the font size. */
    int16_t baseline;
} ui_font_t;

extern const ui_font_t UI_SB20, UI_SB24, UI_SB32, UI_MD22, UI_MD24, UI_MD28, UI_MD108, UI_SB150;
extern const ui_font_t UI_MONO24, UI_MONO32;
extern const ui_font_t UI_ICON20, UI_ICON24, UI_ICON30, UI_ICON52;
