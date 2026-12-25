#include "ui_theme.h"

LV_FONT_DECLARE(ui_font_sb20)
LV_FONT_DECLARE(ui_font_sb24)
LV_FONT_DECLARE(ui_font_sb32)
LV_FONT_DECLARE(ui_font_md22)
LV_FONT_DECLARE(ui_font_md24)
LV_FONT_DECLARE(ui_font_md28)
LV_FONT_DECLARE(ui_font_md108)
LV_FONT_DECLARE(ui_font_sb150)
LV_FONT_DECLARE(ui_font_mono24)
LV_FONT_DECLARE(ui_font_mono32)
LV_FONT_DECLARE(ui_icons_20)
LV_FONT_DECLARE(ui_icons_24)
LV_FONT_DECLARE(ui_icons_30)
LV_FONT_DECLARE(ui_icons_52)

const ui_font_t UI_SB20 = { &ui_font_sb20, 20, 24, 35 };
const ui_font_t UI_SB24 = { &ui_font_sb24, 24, 30, 35 };
const ui_font_t UI_SB32 = { &ui_font_sb32, 32, 40, 35 };
const ui_font_t UI_MD22 = { &ui_font_md22, 22, 27, 35 };
const ui_font_t UI_MD24 = { &ui_font_md24, 24, 30, 35 };
const ui_font_t UI_MD28 = { &ui_font_md28, 28, 34, 35 };
const ui_font_t UI_MD108 = { &ui_font_md108, 108, 108, 35 };
const ui_font_t UI_SB150 = { &ui_font_sb150, 150, 150, 35 };
const ui_font_t UI_MONO24 = { &ui_font_mono24, 24, 30, 31 };
const ui_font_t UI_MONO32 = { &ui_font_mono32, 32, 40, 31 };
/* The icons fill the square of the font size: the baseline is half a size below the center. */
const ui_font_t UI_ICON20 = { &ui_icons_20, 20, 20, 50 };
const ui_font_t UI_ICON24 = { &ui_icons_24, 24, 24, 50 };
const ui_font_t UI_ICON30 = { &ui_icons_30, 30, 30, 50 };
const ui_font_t UI_ICON52 = { &ui_icons_52, 52, 52, 50 };
