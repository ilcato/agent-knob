/* LVGL configuration for the simulator: the entries that matter are the same as in
 * firmware/sdkconfig.defaults. */
#ifndef LV_CONF_H
#define LV_CONF_H

#define LV_COLOR_DEPTH          16
#define LV_USE_STDLIB_MALLOC    LV_STDLIB_CLIB
#define LV_USE_STDLIB_STRING    LV_STDLIB_CLIB
#define LV_USE_STDLIB_SPRINTF   LV_STDLIB_CLIB
#define LV_USE_LOG              1
#define LV_LOG_PRINTF           1
#define LV_USE_FONT_PLACEHOLDER 1
#define LV_TXT_BREAK_CHARS      " ,.;:-_/=&|)]}"
#define LV_BUILD_EXAMPLES       0
#define LV_BUILD_DEMOS          0

#endif
