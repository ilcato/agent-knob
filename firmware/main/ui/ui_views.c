/* The screens. Each one redraws its few elements from scratch: the measurements are those of
 * docs/ui-design.md, sections 2 and 5. */
#include <stdio.h>
#include <string.h>
#include "ui_private.h"
#include "ui_ring.h"
#include "ui_text.h"

#define CX             UI_CENTER
#define SLIDE_PX       40
#define SLIDE_MS       140
#define SCROLL_MS      120
#define CLOSE_MS       250
#define BOOT_MS        (12 * SECOND)
#define BOOT_TURN_MS   1200
#define DETAIL_LEFT    69
#define DETAIL_TOP     128
#define DETAIL_WIDTH   324
#define DETAIL_HEIGHT  210
#define DETAIL_LINE    30
#define SEPARATOR      "  ·  "
#define COUNTS         5
#define COUNTS_WIDTH   360
#define TITLE_WIDTH    380  /* title of the connection screens */
#define UI_IDLE_WIDTH  5

typedef struct {
    lv_color_t full;
    lv_color_t dim;
    const char *icon;
    lv_color_t fill;  /* background of the button */
} style_t;

static lv_obj_t *s_screen;
static lv_obj_t *s_layer;        /* content of the current screen */
static lv_obj_t *s_detail;       /* reading window, if the Detail is open */
static lv_obj_t *s_detail_info;  /* container of "line N of M" */
static uint64_t s_detail_request;
static uint64_t s_detail_print;  /* fingerprint of the text shown in the Detail */
static bool s_detail_unlocks;    /* reading it all unlocks some options */
static bool s_detail_done;       /* it has already been read to the end */
static bool s_text_cut;          /* the text of the request doesn't fit on the screen */
static char s_lines[UI_BLOCK_MAX_BYTES];
static char s_source[UI_BLOCK_MAX_BYTES];

/* ------------------------------------------------------------------ pieces */

static lv_obj_t *container(lv_obj_t *parent)
{
    lv_obj_t *object = lv_obj_create(parent);
    lv_obj_remove_style_all(object);
    lv_obj_set_size(object, LV_PCT(100), LV_PCT(100));
    lv_obj_remove_flag(object, LV_OBJ_FLAG_CLICKABLE | LV_OBJ_FLAG_SCROLLABLE);
    return object;
}

static void pill(lv_obj_t *parent, int32_t y, int32_t width, int32_t height, int32_t radius, lv_color_t fill,
                 lv_color_t border, int32_t border_width)
{
    lv_obj_t *object = container(parent);
    lv_obj_set_size(object, width, height);
    lv_obj_set_pos(object, CX - width / 2, y - height / 2);
    lv_obj_set_style_radius(object, radius, 0);
    lv_obj_set_style_bg_color(object, fill, 0);
    lv_obj_set_style_bg_opa(object, LV_OPA_COVER, 0);
    lv_obj_set_style_border_color(object, border, 0);
    lv_obj_set_style_border_width(object, border_width, 0);
}

static void icon_at(int32_t y, const ui_font_t *font, const char *icon, lv_color_t color)
{
    ui_line(s_layer, y, font, color, icon, 0);
}

static void low_hint(const char *text, lv_color_t color)
{
    ui_line(s_layer, 367, &UI_MD22, color, text, 264);
}

static void low_pill(const char *icon, const char *text, lv_color_t border, lv_color_t color)
{
    pill(s_layer, 373, 164, 48, 24, UI_PILL, border, 2);
    const ui_piece_t pieces[] = {
        { .font = &UI_ICON20, .color = color, .text = icon ? icon : "", .gap = icon ? 6 : 0 },
        { .font = &UI_MD22, .color = color, .text = text },
    };
    ui_row(s_layer, CX, 373, pieces, 2);
}

/* A detent line: where the knob leads in that direction. mark is an optional icon (the
 * checkbox of an answer, the padlock of a locked option). */
static void turn_row_marked(lv_obj_t *parent, int direction, const char *mark, lv_color_t mark_color,
                            const char *text, lv_color_t color)
{
    const ui_piece_t pieces[] = {
        { .font = &UI_ICON20, .color = color, .text = direction > 0 ? UI_ICON_CW : UI_ICON_CCW, .gap = 10 },
        { .font = &UI_ICON20, .color = mark_color, .text = mark != NULL ? mark : "", .gap = mark != NULL ? 8 : 0 },
        { .font = &UI_MD24, .color = UI_T2, .text = text, .max_width = mark != NULL ? 252 : 280 },
    };
    ui_row(parent, CX, direction > 0 ? 325 : 143, pieces, 3);
}

static void turn_row(lv_obj_t *parent, int direction, const char *text, lv_color_t color)
{
    turn_row_marked(parent, direction, NULL, color, text, color);
}

/* A text on several lines, centered around center_y. */
static void centered_block(lv_obj_t *parent, int32_t center_y, const ui_font_t *font, lv_color_t color,
                           const char *text, int32_t width, int max_lines)
{
    bool fits;
    const int lines = ui_text_wrap(font, text, width, max_lines, s_lines, sizeof(s_lines), &fits);
    if (lines > 0) {
        ui_block(parent, CX, center_y - (lines - 1) * font->line_height / 2, font, color, s_lines,
                 LV_TEXT_ALIGN_CENTER);
    }
}

static void toast(void)
{
    if (g_ui.toast_until == 0) {
        return;
    }
    pill(s_layer, 86, 244, 44, 22, lv_color_hex(0x17130A), g_ui.toast_color, 2);
    const ui_piece_t pieces[] = {
        { .font = &UI_ICON20, .color = g_ui.toast_color, .text = g_ui.toast_icon, .gap = 6 },
        { .font = &UI_MD22, .color = UI_T1, .text = g_ui.toast_text, .max_width = TOAST_WIDTH },
    };
    ui_row(s_layer, CX, 86, pieces, 2);
}

static void slide_cb(void *object, int32_t value)
{
    lv_obj_set_style_translate_y(object, value, 0);
}

/* The three central lines slide in the direction of the detent. */
static void slide_in(lv_obj_t *band)
{
    if (g_ui.slide == 0) {
        return;
    }
    lv_anim_t anim;
    lv_anim_init(&anim);
    lv_anim_set_var(&anim, band);
    lv_anim_set_exec_cb(&anim, slide_cb);
    lv_anim_set_values(&anim, g_ui.slide * SLIDE_PX, 0);
    lv_anim_set_duration(&anim, SLIDE_MS);
    lv_anim_set_path_cb(&anim, lv_anim_path_ease_out);
    lv_anim_start(&anim);
}

/* ------------------------------------------------------------------ time and durations */

static bool clock_text(int64_t at, char *out, size_t size)
{
    if (!g_ui.clock_known) {
        return false;
    }
    const int minutes = (int)((at + g_ui.clock_offset) / MINUTE % (24 * 60));
    snprintf(out, size, "%02d:%02d", minutes / 60, minutes % 60);
    return true;
}

/* Days from 1970 to a date in the Gregorian calendar, and vice versa. */
static int64_t days_from_date(int year, int month, int day)
{
    year -= month <= 2;
    const int64_t era = year / 400;
    const int year_of_era = (int)(year - era * 400);
    const int day_of_year = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
    return era * 146097 + year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year - 719468;
}

static void date_text(char *out, size_t size)
{
    const int64_t days = (g_ui.now + g_ui.clock_offset) / (24 * HOUR);  /* January 1, 1970 was a Thursday */
    const int64_t shifted = days + 719468;
    const int day_of_era = (int)(shifted % 146097);
    const int year_of_era = (day_of_era - day_of_era / 1460 + day_of_era / 36524 - day_of_era / 146096) / 365;
    const int day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    const int month_index = (5 * day_of_year + 2) / 153;
    const int day = day_of_year - (153 * month_index + 2) / 5 + 1;
    snprintf(out, size, TR(date), TR(weekdays)[days % 7], day, TR(months)[(month_index + 2) % 12]);
}

/* "2 min ago": how much time has passed since an ISO date in UTC. */
static bool since_text(const char *iso, char *out, size_t size)
{
    int year, month, day, hour, minute, second;
    if (!g_ui.clock_known || iso == NULL ||
        sscanf(iso, "%d-%d-%dT%d:%d:%d", &year, &month, &day, &hour, &minute, &second) != 6) {
        return false;
    }
    const int64_t at = (((days_from_date(year, month, day) * 24 + hour) * 60 + minute) * 60 + second) * SECOND;
    const int64_t minutes = (g_ui.now + g_ui.clock_offset - g_ui.utc_offset - at) / MINUTE;
    if (minutes < 1) {
        snprintf(out, size, "%s", TR(just_now));
    } else if (minutes < 60) {
        snprintf(out, size, TR(minutes_ago), (int)minutes);
    } else if (minutes < 24 * 60) {
        snprintf(out, size, TR(hours_ago), (int)(minutes / 60));
    } else {
        snprintf(out, size, TR(days_ago), (int)(minutes / (24 * 60)));
    }
    return true;
}

/* ------------------------------------------------------------------ styles */

static style_t status_style(knob_thread_status_t status)
{
    switch (status) {
    case KNOB_THREAD_WAITING:
        return (style_t) { UI_AMBER, UI_AMBER_DIM, UI_ICON_QUESTION, UI_BLACK };
    case KNOB_THREAD_ERROR:
        return (style_t) { UI_RED, UI_RED_DIM, UI_ICON_WARN, UI_BLACK };
    case KNOB_THREAD_DONE:
        return (style_t) { UI_GREEN, UI_GREEN_DIM, UI_ICON_CHECK, UI_BLACK };
    case KNOB_THREAD_RUNNING:
        return (style_t) { UI_BLUE, UI_BLUE_DIM, UI_ICON_TERMINAL, UI_BLACK };
    default:
        return (style_t) { UI_GRAY, UI_GRAY_DIM, "", UI_BLACK };
    }
}

static const char *status_word(knob_thread_status_t status)
{
    switch (status) {
    case KNOB_THREAD_RUNNING:
        return TR(status_running);
    case KNOB_THREAD_WAITING:
        return TR(status_waiting);
    case KNOB_THREAD_DONE:
        return TR(status_done);
    case KNOB_THREAD_ERROR:
        return TR(status_error);
    default:
        return TR(status_idle);
    }
}

static style_t option_style(const knob_waiting_t *item, const knob_option_t *option)
{
    if (item->is_question) {
        return (style_t) { UI_VIOLET, UI_VIOLET_DIM, "", lv_color_hex(0x1F1830) };
    }
    if (option->warning != NULL || strcmp(option->decision, "acceptAlways") == 0) {
        return (style_t) { UI_AMBER, UI_AMBER_DIM, UI_ICON_WARN, lv_color_hex(0x2B1E05) };
    }
    if (strcmp(option->decision, "decline") == 0) {
        return (style_t) { UI_RED, UI_RED_DIM, UI_ICON_CROSS, lv_color_hex(0x2E110F) };
    }
    if (strcmp(option->decision, "cancel") == 0) {
        return (style_t) { UI_GRAY, UI_GRAY_DIM, UI_ICON_CROSS, UI_PANEL };
    }
    return (style_t) { UI_GREEN, UI_GREEN_DIM, UI_ICON_CHECK, lv_color_hex(0x0A2A20) };
}

static style_t item_style(const knob_waiting_t *item, const ui_item_t *target)
{
    if (target->kind == UI_ITEM_OPTION) {
        return option_style(item, target->option);
    }
    if (target->kind == UI_ITEM_RESTART) {
        return (style_t) { UI_GRAY, UI_GRAY_DIM, UI_ICON_CCW, UI_PANEL };
    }
    if (!ui_item_ready(item, target)) {
        return (style_t) { UI_GRAY, UI_GRAY_DIM, UI_ICON_CHECK, UI_BLACK };
    }
    return (style_t) { UI_GREEN, UI_GREEN_DIM, UI_ICON_CHECK, lv_color_hex(0x0A2A20) };
}

/* The dashed amber of the options with a warning. */
static bool is_warning(const style_t *style)
{
    return strcmp(style->icon, UI_ICON_WARN) == 0;
}

lv_color_t ui_item_color(const knob_waiting_t *item, const ui_item_t *target)
{
    return item_style(item, target).full;
}

/* The standard options arrive without a label: here they get the one of the language in use. */
static const char *option_label(const knob_option_t *option)
{
    if (option->label[0] != '\0') {
        return option->label;
    }
    return strcmp(option->decision, "accept") == 0             ? TR(accept)
           : strcmp(option->decision, "acceptForSession") == 0 ? TR(accept_for_session)
           : strcmp(option->decision, "acceptAlways") == 0     ? TR(accept_always)
           : strcmp(option->decision, "decline") == 0          ? TR(decline)
           : strcmp(option->decision, "cancel") == 0           ? TR(cancel)
                                                               : option->decision;
}

const char *ui_option_label(const knob_option_t *option)
{
    return option_label(option);
}

static const char *item_label(const ui_item_t *target)
{
    switch (target->kind) {
    case UI_ITEM_CONFIRM:
        return TR(confirm);
    case UI_ITEM_SEND:
        return TR(send_answers);
    case UI_ITEM_RESTART:
        return TR(restart);
    default:
        return option_label(target->option);
    }
}

static bool is_command(const knob_waiting_t *item)
{
    return !item->is_question && strcmp(item->kind, "command") == 0 && item->summary[0] != '\0';
}

/* The type of request: the word in uppercase, or the sentence that takes the place of the text. */
static const char *request_kind(const knob_waiting_t *item, bool sentence)
{
    if (item->is_question) {
        return sentence ? TR(ask_question) : TR(kind_question);
    }
    if (strcmp(item->kind, "command") == 0) {
        return sentence ? TR(ask_command) : TR(kind_command);
    }
    if (strcmp(item->kind, "file-change") == 0) {
        return sentence ? TR(ask_file_change) : TR(kind_file_change);
    }
    if (strcmp(item->kind, "file-read") == 0) {
        return sentence ? TR(ask_file_read) : TR(kind_file_read);
    }
    if (strcmp(item->kind, "permission") == 0) {
        return sentence ? TR(ask_permission) : TR(kind_permission);
    }
    if (strcmp(item->kind, "mcp-elicitation") == 0) {
        return sentence ? TR(ask_mcp) : TR(kind_mcp);
    }
    if (strcmp(item->kind, "unknown") == 0) {
        return sentence ? TR(ask_unknown) : TR(kind_other);
    }
    return sentence ? TR(ask_other) : TR(kind_other);
}

static const char *request_word(const knob_waiting_t *item)
{
    return request_kind(item, false);
}

static const char *request_icon(const knob_waiting_t *item)
{
    return item->is_question                           ? UI_ICON_QUESTION
           : is_command(item)                          ? UI_ICON_TERMINAL
           : strcmp(item->kind, "file-change") == 0    ? UI_ICON_PENCIL
           : strcmp(item->kind, "file-read") == 0      ? UI_ICON_EYE
           : strcmp(item->kind, "mcp-elicitation") == 0 ? UI_ICON_PLUG
                                                       : UI_ICON_SHIELD;
}

static lv_color_t request_color(const knob_waiting_t *item)
{
    return item->is_question ? UI_VIOLET : UI_AMBER;
}

const char *ui_request_summary(const knob_waiting_t *item)
{
    if (item->is_question) {
        return item->question_count > 0 ? item->questions[0].question : request_kind(item, true);
    }
    return item->summary[0] != '\0' ? item->summary : request_kind(item, true);
}

static const char *request_text(const knob_waiting_t *item)
{
    return item->detail != NULL && item->detail[0] != '\0' ? item->detail : ui_request_summary(item);
}

/* A command as it must be shown: line breaks are visible, tabs become two spaces. */
static const char *command_text(const char *text)
{
    size_t length = 0;
    for (; *text != '\0' && length + 8 < sizeof(s_source); ++text) {
        const char *piece = *text == '\n' ? "⏎\n" : *text == '\t' ? "  " : NULL;
        if (piece != NULL) {
            length += (size_t)snprintf(s_source + length, sizeof(s_source) - length, "%s", piece);
        } else {
            s_source[length++] = *text;
        }
    }
    s_source[length] = '\0';
    return s_source;
}

/* ------------------------------------------------------------------ rings */

typedef enum { RING_NORMAL, RING_STALE, RING_THIN } ring_mode_t;

static void thread_ring(ring_mode_t mode, float rotation)
{
    int indices[KNOB_MAX_THREADS];
    const int listed = ui_listed_threads(indices);
    if (listed == 0) {
        if (mode != RING_THIN) {
            ui_ring_arc(0, 360, UI_RING_RADIUS, 2, UI_TRACK);
        }
        return;
    }
    const int count = listed > 12 ? 12 : listed;
    const float step = 360.0f / count;
    const float inset = mode == RING_THIN ? 2.2f : 3.4f;
    for (int i = 0; i < count; ++i) {
        /* The last segment gathers the others; the idle ones are at the end, so the first one counts. */
        const bool others = listed > 12 && i == 11;
        const knob_thread_status_t first = ui_thread_status(&g_ui.state->threads[indices[i]]);
        const knob_thread_status_t status = others ? KNOB_THREAD_IDLE : first;
        const style_t style = status_style(status);
        const float from = i * step + inset + rotation;
        const float to = (i + 1) * step - inset + rotation;
        const bool selected = i == (g_ui.selection > 11 ? 11 : g_ui.selection);
        if (mode == RING_THIN) {
            const bool bright = status == KNOB_THREAD_WAITING && !ui_quiet();
            ui_ring_arc(from, to, 224, 4, bright ? style.full : style.dim);
        } else if (selected && mode == RING_NORMAL) {
            ui_ring_arc(from, to, UI_FOCUS_RADIUS, UI_FOCUS_WIDTH, style.full);
            ui_ring_pointer((i + 0.5f) * step, style.full);
        } else if (first == KNOB_THREAD_IDLE) {
            ui_ring_arc(from, to, UI_RING_RADIUS, UI_IDLE_WIDTH, style.dim);
        } else if (mode == RING_STALE || g_ui.selection >= 0) {
            ui_ring_arc(from, to, UI_RING_RADIUS, UI_RING_WIDTH, style.dim);
        } else if (status == KNOB_THREAD_WAITING) {
            ui_ring_breathing(from, to, UI_RING_RADIUS, UI_RING_WIDTH, style.full, style.dim);
        } else {
            ui_ring_arc(from, to, UI_RING_RADIUS, UI_RING_WIDTH, others ? style.dim : style.full);
        }
    }
}

/* The options of a request. In read-only the ring is outline only. */
static void option_ring(const knob_waiting_t *item, const knob_option_t *options, int count)
{
    const float step = count > 0 ? 360.0f / count : 360.0f;
    for (int i = 0; i < count; ++i) {
        const style_t style = option_style(item, &options[i]);
        const float from = i * step + (i == 0 ? 7 : 3.4f);
        const float to = (i + 1) * step - (i == count - 1 ? 7 : 3.4f);
        ui_ring_arc(from, to, UI_RING_RADIUS, 2, i == g_ui.focus - 1 ? style.full : style.dim);
    }
    ui_ring_dot(g_ui.focus == 0 ? UI_T1 : UI_T3);
}

/* The positions of a request that can be answered: the one in focus is lit, and so are the answers
 * already chosen. */
static void item_ring(const knob_waiting_t *item, int count)
{
    const float step = 360.0f / count;
    const unsigned picks = ui_picks(item, LV_MIN(ui_question_index(item), KNOB_MAX_QUESTIONS - 1));
    for (int i = 0; i < count; ++i) {
        const ui_item_t target = ui_item_at(item, i + 1);
        const style_t style = item_style(item, &target);
        const bool focus = i == g_ui.focus - 1;
        const bool picked = item->is_question && target.kind == UI_ITEM_OPTION && (picks >> target.index & 1) != 0;
        const int radius = focus ? UI_FOCUS_RADIUS : UI_RING_RADIUS;
        const int width = focus ? UI_FOCUS_WIDTH : UI_RING_WIDTH;
        const float from = i * step + (i == 0 ? 7 : 3.4f);
        const float to = (i + 1) * step - (i == count - 1 ? 7 : 3.4f);
        if (focus && ui_awaiting_result()) {
            ui_ring_breathing(from, to, radius, width, style.full, style.dim);
        } else if (!focus && is_warning(&style)) {
            ui_ring_dashed(from, to, radius, width, style.dim, 3, 2);
        } else {
            ui_ring_arc(from, to, radius, width, focus || picked ? style.full : style.dim);
        }
    }
    ui_ring_dot(g_ui.focus == 0 ? UI_T1 : UI_T3);
}

/* ------------------------------------------------------------------ Dial */

/* "1 error · 3 working · 1 done", with the numbers in the status color. */
static void counts_row(int32_t y, bool colored)
{
    const struct {
        knob_thread_status_t status;
        const char *const *words;
    } parts[COUNTS] = {
        { KNOB_THREAD_WAITING, TR(count_waiting) }, { KNOB_THREAD_ERROR, TR(count_error) },
        { KNOB_THREAD_RUNNING, TR(count_running) }, { KNOB_THREAD_DONE, TR(count_done) },
        { KNOB_THREAD_IDLE, TR(count_idle) },
    };
    int counts[COUNTS];
    char texts[COUNTS][2][32];
    lv_obj_t *row = container(s_layer);
    int32_t total = 0;
    int32_t widths[COUNTS] = { 0 };
    int shown = 0;
    for (int i = 0; i < COUNTS; ++i) {
        counts[i] = ui_count_threads(parts[i].status);
        if (counts[i] == 0) {
            continue;
        }
        snprintf(texts[i][0], sizeof(texts[i][0]), "%d", counts[i]);
        snprintf(texts[i][1], sizeof(texts[i][1]), " %s", parts[i].words[counts[i] != 1]);
        widths[i] = ui_text_width(&UI_SB24, texts[i][0], 0) + ui_text_width(&UI_MD24, texts[i][1], 0);
        const int32_t added = widths[i] + (shown > 0 ? 30 : 0);
        if (total + added > COUNTS_WIDTH) {
            counts[i] = 0;  /* the idle ones are last: if there is no room, they are left out */
            continue;
        }
        total += added;
        ++shown;
    }
    int32_t x = CX - total / 2;
    for (int i = 0; i < COUNTS; ++i) {
        if (counts[i] == 0) {
            continue;
        }
        const ui_piece_t pieces[] = {
            { .font = &UI_SB24, .color = colored ? status_style(parts[i].status).full : UI_T3, .text = texts[i][0] },
            { .font = &UI_MD24, .color = colored ? UI_T2 : UI_T3, .text = texts[i][1] },
        };
        ui_row(row, x + widths[i] / 2, y, pieces, 2);
        x += widths[i];
        if (--shown > 0) {
            const ui_piece_t dot = { .font = &UI_MD24, .color = UI_T3, .text = "·" };
            ui_row(row, x + 15, y, &dot, 1);
            x += 30;
        }
    }
}

static void status_icons(void)
{
    if (g_ui.settings.volume == 0 && !ui_quiet()) {
        icon_at(400, &UI_ICON20, UI_ICON_SPEAKER_OFF, UI_T3);
    }
}

static void half_hour_text(int half_hour, char *out, size_t size)
{
    snprintf(out, size, "%02d:%02d", half_hour / 2, half_hour % 2 * 30);
}

/* The line at the top of the Dial. A toast takes its place. */
static void dial_caption(int32_t y, const char *icon, const char *text, lv_color_t color)
{
    if (g_ui.toast_until == 0) {
        ui_caption(s_layer, y, icon, text, color);
    }
}

static void quiet_caption(int32_t y)
{
    dial_caption(y, UI_ICON_MOON, g_ui.dnd == DND_OFF && g_ui.night ? TR(night_caption) : TR(dnd_caption), UI_T3);
}

static void quiet_until_text(char *out, size_t size)
{
    char clock[8];
    if (g_ui.dnd == DND_OFF && g_ui.night) {
        half_hour_text(g_ui.settings.night_to, clock, sizeof(clock));
        snprintf(out, size, TR(dnd_until), clock);
    } else if (g_ui.dnd_until != 0 && clock_text(g_ui.dnd_until, clock, sizeof(clock))) {
        snprintf(out, size, TR(dnd_until), clock);
    } else {
        snprintf(out, size, "%s", TR(dnd_until_off));
    }
}

/* Who has been waiting the longest: project, request in short form and age. */
static void oldest_request(void)
{
    if (g_ui.state->waiting_count == 0) {
        int indices[KNOB_MAX_THREADS];
        if (ui_listed_threads(indices) > 0) {
            ui_line(s_layer, 298, &UI_SB32, UI_T1, g_ui.state->threads[indices[0]].project, 330);
        }
        ui_line(s_layer, 334, &UI_MD22, UI_T2, TR(answer_on_computer), 330);
        return;
    }
    const knob_waiting_t *item = &g_ui.state->waiting[0];
    const knob_thread_t *thread = ui_find_thread(item->thread_id);
    const ui_piece_t who[] = {
        { .font = &UI_ICON24, .color = UI_AMBER, .text = request_icon(item), .gap = 8 },
        { .font = &UI_SB32, .color = UI_T1, .text = thread != NULL ? thread->project : "", .max_width = 300 },
    };
    ui_row(s_layer, CX, 298, who, 2);
    if (is_command(item)) {
        const ui_piece_t what[] = {
            { .font = &UI_MONO24, .color = UI_AMBER_DIM, .text = "$", .gap = 12 },
            { .font = &UI_MONO24, .color = UI_T2, .text = item->summary, .max_width = 300 },
        };
        ui_row(s_layer, CX, 334, what, 2);
    } else {
        ui_line(s_layer, 334, &UI_MD24, UI_T2, ui_request_summary(item), 316);
    }
    char since[24];
    if (since_text(item->created_at, since, sizeof(since))) {
        ui_line(s_layer, 368, &UI_MD22, UI_T3, since, 240);
    }
}

static void dial_quiet(void)
{
    const bool demo = g_ui.state->source == KNOB_SOURCE_DEMO;
    char text[24];
    int indices[KNOB_MAX_THREADS];
    const int listed = ui_listed_threads(indices);
    if (ui_quiet()) {
        quiet_caption(112);
    } else if (demo) {
        dial_caption(112, NULL, TR(demo), UI_AMBER);
    } else if (g_ui.clock_known) {
        date_text(text, sizeof(text));
        dial_caption(112, NULL, text, UI_T3);
    }
    if (clock_text(g_ui.now, text, sizeof(text))) {
        ui_line(s_layer, 216, &UI_MD108, UI_T1, text, 0);
    } else if (listed > 0) {
        /* Without the time, the most important count. */
        const knob_thread_status_t status = ui_thread_status(&g_ui.state->threads[indices[0]]);
        snprintf(text, sizeof(text), "%d", ui_count_threads(status));
        ui_line(s_layer, 208, &UI_SB150, status_style(status).full, text, 0);
    }
    if (listed > 0) {
        counts_row(310, true);
    } else {
        ui_line(s_layer, g_ui.clock_known ? 310 : CX, &UI_MD24, UI_T2, TR(no_agents), 0);
    }
}

static void dial_overview(void)
{
    const int waiting = ui_count_threads(KNOB_THREAD_WAITING);
    if (waiting == 0) {
        dial_quiet();
        return;
    }
    char number[12];
    snprintf(number, sizeof(number), "%d", waiting);
    if (ui_quiet()) {
        char until[32];
        quiet_caption(108);
        ui_line(s_layer, 212, &UI_SB150, UI_AMBER_DIM, number, 0);
        ui_line(s_layer, 306, &UI_MD24, UI_T2, TR(waits)[waiting != 1], 0);
        quiet_until_text(until, sizeof(until));
        ui_line(s_layer, 342, &UI_MD22, UI_T3, until, 0);
        return;
    }
    const bool demo = g_ui.state->source == KNOB_SOURCE_DEMO;
    dial_caption(104, NULL, demo ? TR(demo) : TR(waits_caption)[waiting != 1], UI_AMBER);
    ui_line(s_layer, 208, &UI_SB150, UI_AMBER, number, 0);
    oldest_request();
}

/* "Claude · 12 min ago", or "Claude · T3 · 12 min ago" if the bridge says where it comes from. If
 * it doesn't all fit, the agent's name is shortened: the other two can always be read. */
static void agent_line(int32_t y, const knob_thread_t *thread, const char *time, int32_t max_width)
{
    char agent[64];
    char rest[64];
    char text[sizeof(agent) + sizeof(rest)];
    snprintf(agent, sizeof(agent), "%s", thread->provider);
    if (agent[0] >= 'a' && agent[0] <= 'z') {
        agent[0] = (char)(agent[0] - 'a' + 'A');
    }
    snprintf(rest, sizeof(rest), "%s%.23s%s%s", thread->origin != NULL ? SEPARATOR : "",
             thread->origin != NULL ? thread->origin : "", time[0] != '\0' ? SEPARATOR : "", time);
    ui_text_fit(&UI_MD22, agent, max_width - ui_text_width(&UI_MD22, rest, 0), text, sizeof(agent));
    /* For an agent without a name the rest remains, without the separator in front. */
    const bool nameless = text[0] == '\0' && rest[0] != '\0';
    strcat(text, nameless ? rest + strlen(SEPARATOR) : rest);
    ui_line(s_layer, y, &UI_MD22, UI_T3, text, max_width);
}

static void dial_selection(void)
{
    int indices[KNOB_MAX_THREADS];
    const int listed = ui_listed_threads(indices);
    const knob_thread_t *thread = &g_ui.state->threads[indices[g_ui.selection]];
    const knob_thread_status_t status = ui_thread_status(thread);
    char text[64];
    dial_caption(100, NULL, status_word(status), status_style(status).full);
    ui_line(s_layer, 152, &UI_SB32, UI_T1, thread->project, 330);
    centered_block(s_layer, 216, &UI_MD28, UI_T2, thread->title, 350, 2);
    char since[24] = "";
    (void)since_text(thread->since, since, sizeof(since));
    agent_line(284, thread, since, 330);
    ui_line(s_layer, 340, &UI_MD22, UI_T3,
            status == KNOB_THREAD_WAITING ? TR(tap_to_open) : TR(tap_for_details), 0);
    snprintf(text, sizeof(text), TR(position), g_ui.selection + 1, listed);
    ui_line(s_layer, 384, &UI_SB20, UI_T3, text, 0);
}

static void draw_dial(void)
{
    thread_ring(ui_quiet() ? RING_STALE : RING_NORMAL, 0);
    if (g_ui.selection >= 0) {
        dial_selection();
    } else {
        dial_overview();
        status_icons();
    }
    toast();
}

/* ------------------------------------------------------------------ Request */

static void request_dots(int index, int count)
{
    char text[32];
    if (count > 8) {
        snprintf(text, sizeof(text), "%d / %d", index + 1, count);
        ui_line(s_layer, 409, &UI_SB20, UI_T3, text, 0);
        return;
    }
    for (int i = 0; count > 1 && i < count; ++i) {
        const int size = i == index ? 9 : 7;
        lv_obj_t *dot = container(s_layer);
        lv_obj_set_size(dot, size, size);
        lv_obj_set_pos(dot, CX - (count - 1) * 8 + i * 16 - size / 2, 413 - size / 2);
        lv_obj_set_style_radius(dot, LV_RADIUS_CIRCLE, 0);
        lv_obj_set_style_bg_opa(dot, LV_OPA_COVER, 0);
        lv_obj_set_style_bg_color(dot, i == index ? UI_T1 : UI_AMBER_DIM, 0);
    }
}

/* A text already composed in s_lines. */
typedef struct {
    const ui_font_t *font;
    int lines;
    bool fits;
} layout_t;

/* The command, at the largest size at which it fits in full. */
static layout_t lay_out_command(const char *command)
{
    static const struct {
        const ui_font_t *font;
        int32_t width;
        int lines;
    } STEPS[] = { { &UI_MONO32, 320, 3 }, { &UI_MONO24, 336, 4 } };
    const char *text = command_text(command);
    layout_t layout = { 0 };
    for (int i = 0; i < 2 && !layout.fits; ++i) {
        layout.font = STEPS[i].font;
        layout.lines = ui_text_wrap(layout.font, text, STEPS[i].width, STEPS[i].lines, s_lines, sizeof(s_lines),
                                    &layout.fits);
    }
    return layout;
}

/* The prompt sits outside the block. */
static bool command_block(lv_obj_t *parent, const char *command)
{
    const layout_t layout = lay_out_command(command);
    const ui_font_t *font = layout.font;
    const int32_t prompt = font->size;  /* "$" and a space: two characters half the font size wide */
    const int32_t left = CX - (ui_block_width(font, s_lines) + prompt) / 2;
    const int32_t first = CX - (layout.lines - 1) * font->line_height / 2;
    ui_block(parent, left, first, font, UI_AMBER, "$", LV_TEXT_ALIGN_LEFT);
    ui_block(parent, left + prompt, first, font, UI_T1, s_lines, LV_TEXT_ALIGN_LEFT);
    return layout.fits;
}

static layout_t lay_out_text(const char *text)
{
    static const struct {
        const ui_font_t *font;
        int lines;
    } STEPS[] = { { &UI_SB32, 3 }, { &UI_MD28, 4 }, { &UI_MD24, 4 } };
    layout_t layout = { 0 };
    for (int i = 0; i < 3 && !layout.fits; ++i) {
        layout.font = STEPS[i].font;
        layout.lines = ui_text_wrap(layout.font, text, 348, STEPS[i].lines, s_lines, sizeof(s_lines), &layout.fits);
    }
    return layout;
}

static bool text_block(lv_obj_t *parent, const char *text)
{
    const layout_t layout = lay_out_text(text);
    ui_block(parent, CX, CX - (layout.lines - 1) * layout.font->line_height / 2, layout.font, UI_T1, s_lines,
             LV_TEXT_ALIGN_CENTER);
    return layout.fits;
}

/* The file name of a request that shows a path, NULL for the others. */
static const char *file_name(const knob_waiting_t *item)
{
    const char *slash = strrchr(item->summary, '/');
    const bool is_path = strncmp(item->kind, "file-", 5) == 0 && strpbrk(item->summary, " \n") == NULL;
    return is_path && slash != NULL ? slash + 1 : NULL;
}

/* Folder and name on their two lines, without cuts. */
static bool path_fits(const char *path, const char *name)
{
    char folder[256];
    const int length = snprintf(folder, sizeof(folder), "%.*s", (int)(name - path), path);
    return length < (int)sizeof(folder) && ui_text_width(&UI_MONO24, folder, 0) <= 344 &&
           ui_text_width(&UI_MONO32, name, 0) <= 352;
}

/* A path too long for two lines, shown in full: it can be approved from here. */
static layout_t lay_out_path(const char *path)
{
    layout_t layout = { .font = &UI_MONO24 };
    layout.lines = ui_text_wrap(layout.font, path, 348, 4, s_lines, sizeof(s_lines), &layout.fits);
    return layout;
}

/* A path: the folder above, the file name below and in large type. */
static void path_block(lv_obj_t *parent, const char *path)
{
    const char *name = strrchr(path, '/');
    char folder[256];
    snprintf(folder, sizeof(folder), "%.*s", (int)(name + 1 - path), path);
    ui_text_fit_folder(&UI_MONO24, folder, 344, s_lines, sizeof(s_lines));
    ui_line(parent, 212, &UI_MONO24, UI_T2, s_lines, 0);
    ui_text_fit_middle(&UI_MONO32, name + 1, 352, s_lines, sizeof(s_lines));
    ui_line(parent, 252, &UI_MONO32, UI_T1, s_lines, 0);
}

bool ui_views_text_cut(const knob_waiting_t *item)
{
    const char *name = file_name(item);
    if (name != NULL) {
        return !path_fits(item->summary, name) && !lay_out_path(item->summary).fits;
    }
    return !(is_command(item) ? lay_out_command(request_text(item)) : lay_out_text(request_text(item))).fits;
}

/* The text of the request, at rest. false if it is not all visible. */
static bool request_block(lv_obj_t *parent, const knob_waiting_t *item)
{
    const char *name = file_name(item);
    if (name == NULL) {
        return is_command(item) ? command_block(parent, request_text(item)) : text_block(parent, request_text(item));
    }
    if (!ui_can_answer(item)) {
        path_block(parent, item->summary);
        return true;
    }
    /* There is more than the path: it doesn't lock the options, but "Read all" says so. */
    const bool whole = strcmp(request_text(item), item->summary) == 0;
    if (path_fits(item->summary, name)) {
        path_block(parent, item->summary);
        return whole;
    }
    const layout_t layout = lay_out_path(item->summary);
    ui_block(parent, CX, CX - (layout.lines - 1) * layout.font->line_height / 2, layout.font, UI_T1, s_lines,
             LV_TEXT_ALIGN_CENTER);
    return layout.fits && whole;
}

/* What is being decided, in one line: the current question or the request. */
static const char *choice_subject(const knob_waiting_t *item, const knob_thread_t *thread)
{
    const size_t index = (size_t)ui_question_index(item);
    if (item->question_count > 0 && index == item->question_count) {
        return thread != NULL ? thread->title : "";
    }
    return item->question_count > 0 ? item->questions[index].question : ui_request_summary(item);
}

static void request_header(const knob_waiting_t *item, const knob_thread_t *thread)
{
    const lv_color_t color = request_color(item);
    const ui_piece_t who[] = {
        { .font = &UI_ICON24, .color = color, .text = request_icon(item), .gap = 8 },
        { .font = &UI_SB24, .color = UI_T1, .text = thread != NULL ? thread->project : "", .max_width = 170 },
    };
    ui_row(s_layer, CX, 75, who, 2);
    if (g_ui.focus > 0) {
        /* While choosing, what is being decided stays in view. */
        if (is_command(item)) {
            const ui_piece_t what[] = {
                { .font = &UI_MONO24, .color = UI_AMBER_DIM, .text = "$", .gap = 12 },
                { .font = &UI_MONO24, .color = UI_T2, .text = item->summary, .max_width = 252 },
            };
            ui_row(s_layer, CX, 107, what, 2);
        } else {
            ui_line(s_layer, 107, &UI_MD22, UI_T2, choice_subject(item, thread), 276);
        }
        return;
    }
    char word[32];
    const size_t index = (size_t)ui_question_index(item);
    const bool recap = item->question_count > 0 && index == item->question_count;
    if (recap) {
        snprintf(word, sizeof(word), "%s", TR(recap));
    } else if (item->question_count > 1) {
        snprintf(word, sizeof(word), "%s %u/%u", request_word(item), (unsigned)index + 1,
                 (unsigned)item->question_count);
    } else {
        snprintf(word, sizeof(word), "%s", request_word(item));
    }
    const char *title = item->question_count > 0 && !recap ? item->questions[index].header
                        : thread != NULL                   ? thread->title
                                                           : "";
    const int32_t used = ui_text_width(&UI_SB20, word, 2) + ui_text_width(&UI_MD22, SEPARATOR, 0);
    const ui_piece_t what[] = {
        { .font = &UI_SB20, .color = color, .text = word, .letter_space = 2 },
        { .font = &UI_MD22, .color = UI_T2, .text = SEPARATOR },
        { .font = &UI_MD22, .color = UI_T2, .text = title, .max_width = (int16_t)(276 - used) },
    };
    ui_row(s_layer, CX, 107, what, 3);
}

/* The button of the option in focus, turned off: this request is answered on the computer. */
static void option_pill(lv_obj_t *parent, const knob_waiting_t *item, const knob_option_t *option)
{
    const style_t style = option_style(item, option);
    const char *note = option->warning != NULL ? option->warning : option->description;
    const char *text = option_label(option);
    pill(parent, CX, 360, 132, 34, UI_BLACK, UI_LINE, 2);

    const int32_t icon_width = style.icon[0] != '\0' ? 42 : 0;
    const bool large = ui_text_width(&UI_SB32, text, 0) <= 328 - icon_width;
    if (large) {
        const ui_piece_t label[] = {
            { .font = &UI_ICON30, .color = UI_T3, .text = style.icon, .gap = icon_width ? 12 : 0 },
            { .font = &UI_SB32, .color = UI_T2, .text = text },
        };
        ui_row(parent, CX, CX - (note != NULL ? 26 : 20), label, 2);
    } else {
        centered_block(parent, CX - 28, &UI_MD24, UI_T2, text, 328, 2);
    }
    if (note != NULL) {
        centered_block(parent, CX + (large ? 24 : 32), &UI_MD22, option->warning != NULL ? UI_AMBER : UI_T3, note,
                       328, large ? 2 : 1);
    } else {
        const ui_piece_t where[] = {
            { .font = &UI_ICON20, .color = UI_T3, .text = UI_ICON_MONITOR, .gap = 8 },
            { .font = &UI_MD22, .color = UI_T3, .text = TR(answer_on_computer) },
        };
        ui_row(parent, CX, CX + (large ? 26 : 34), where, 2);
    }
}

/* "Lint, Unit tests": the answers chosen for a question. */
static void picks_text(const knob_waiting_t *item, int question, char *out, size_t size)
{
    const unsigned picks = ui_picks(item, question);
    size_t length = 0;
    out[0] = '\0';
    for (size_t i = 0; i < item->questions[question].option_count && length < size; ++i) {
        if ((picks >> i & 1) != 0) {
            length += (size_t)snprintf(out + length, size - length, "%s%s", length > 0 ? ", " : "",
                                       item->questions[question].options[i].label);
        }
    }
}

/* Icon and label of the option, at the largest size at which they fit. */
typedef struct {
    const ui_font_t *font;
    int lines;  /* lines of the label */
    int note_lines;
    bool fits;
} option_layout_t;

static option_layout_t lay_out_option(const char *label, const char *note, bool icon)
{
    option_layout_t layout = { .font = &UI_SB32, .lines = 1, .note_lines = 2, .fits = true };
    bool fits;
    if (ui_text_width(&UI_SB32, label, 0) > 328 - (icon ? 42 : 0)) {
        layout.font = &UI_MD24;
        layout.note_lines = note != NULL ? 1 : 0;
        layout.lines = ui_text_wrap(&UI_MD24, label, 328, note != NULL ? 2 : 3, s_lines, sizeof(s_lines), &layout.fits);
    }
    if (note != NULL) {
        (void)ui_text_wrap(&UI_MD22, note, 328, layout.note_lines, s_lines, sizeof(s_lines), &fits);
        layout.fits = layout.fits && fits;
    }
    return layout;
}

bool ui_views_option_cut(const knob_waiting_t *item, const knob_option_t *option)
{
    return !lay_out_option(option_label(option), option->warning, option_style(item, option).icon[0] != '\0').fits;
}

/* The button in focus of a request that can be answered. */
static void item_pill(lv_obj_t *parent, const knob_waiting_t *item, const ui_item_t *target)
{
    const style_t style = item_style(item, target);
    const ui_lock_t lock = ui_item_lock(item, target);
    const bool ready = ui_item_ready(item, target);
    const bool sending = ui_awaiting_result();
    const bool open = lock == UI_OPEN && ready;
    const int question = ui_question_index(item);
    const char *icon = lock != UI_OPEN ? UI_ICON_LOCK : style.icon;
    lv_color_t note_color = UI_T2;
    char text[340];
    const char *note = NULL;
    if (target->kind == UI_ITEM_OPTION && item->is_question && item->questions[question].multi_select) {
        icon = (ui_picks(item, question) >> target->index & 1) != 0 ? UI_ICON_BOX_ON : UI_ICON_BOX;
    }
    if (lock == UI_UNREAD) {
        note = TR(read_to_unlock);
        note_color = UI_AMBER;
    } else if (lock == UI_COMPUTER_ONLY) {
        note = TR(incomplete_text);
        note_color = UI_AMBER;
    } else if (target->kind == UI_ITEM_CONFIRM) {
        if (ready) {
            picks_text(item, question, text, sizeof(text));
        } else {
            snprintf(text, sizeof(text), TR(choose_at_least), item->questions[question].min_selections);
        }
        note = text;
    } else if (target->kind == UI_ITEM_OPTION) {
        note = target->option->warning != NULL ? target->option->warning : target->option->description;
        note_color = target->option->warning != NULL ? UI_AMBER : UI_T2;
    }
    if (item->is_question && item->truncated && target->kind != UI_ITEM_CONFIRM && ui_needs_hold(item, target)) {
        note = TR(incomplete_text);
        note_color = UI_AMBER;
    }
    note = note != NULL && note[0] != '\0' && !sending ? note : NULL;

    const lv_color_t fill = g_ui.holding ? lv_color_mix(style.full, style.fill, 38) : open ? style.fill : UI_BLACK;
    pill(parent, CX, 360, 132, 34, fill, open ? style.full : UI_LINE, is_warning(&style) && open ? 3 : 2);

    const char *label = sending ? TR(sending) : item_label(target);
    const bool has_icon = icon[0] != '\0' && !sending;
    const option_layout_t layout = lay_out_option(label, note, has_icon);
    const lv_color_t label_color = open ? UI_T1 : UI_T2;
    if (layout.font == &UI_SB32) {
        const ui_piece_t pieces[] = {
            { .font = &UI_ICON30, .color = open ? style.full : lock != UI_OPEN ? UI_AMBER : UI_T3,
              .text = has_icon ? icon : "", .gap = has_icon ? 12 : 0 },
            { .font = &UI_SB32, .color = label_color, .text = label },
        };
        ui_row(parent, CX, CX - (note != NULL ? 26 : 0), pieces, 2);
        if (note != NULL) {
            centered_block(parent, CX + 24, &UI_MD22, note_color, note, 328, layout.note_lines);
        }
    } else {
        centered_block(parent, CX - (note != NULL ? 20 : 0), &UI_MD24, label_color, label, 328, note != NULL ? 2 : 3);
        if (note != NULL) {
            centered_block(parent, CX + 38, &UI_MD22, note_color, note, 328, layout.note_lines);
        }
    }
}

/* What the next gesture on the button in focus does. */
static void item_hint(const knob_waiting_t *item, const ui_item_t *target)
{
    const ui_lock_t lock = ui_item_lock(item, target);
    const int question = ui_question_index(item);
    char text[64];
    if (ui_awaiting_result()) {
        return;
    }
    if (lock == UI_UNREAD) {
        low_hint(TR(tap_to_read), UI_T2);
    } else if (lock == UI_COMPUTER_ONLY) {
        low_hint(TR(approve_on_computer), UI_T2);
    } else if (!ui_item_ready(item, target)) {
        /* the button already says what is missing */
    } else if (g_ui.holding) {
        low_hint(TR(keep_holding), UI_AMBER);
    } else if (ui_needs_hold(item, target)) {
        low_hint(TR(hold_to_confirm), UI_AMBER);
    } else if (g_ui.hint_until != 0) {
        low_hint(TR(one_tap), UI_T1);
    } else if (g_ui.retry) {
        low_hint(TR(tap_to_retry), UI_T2);
    } else if (target->kind == UI_ITEM_OPTION && item->is_question && item->questions[question].multi_select) {
        snprintf(text, sizeof(text), TR(tap_to_check), __builtin_popcount(ui_picks(item, question)));
        low_hint(text, UI_T2);
    } else if (target->kind == UI_ITEM_SEND || (target->kind == UI_ITEM_CONFIRM && item->question_count == 1)) {
        low_hint(TR(tap_to_send), UI_T2);
    } else {
        low_hint(TR(tap_to_confirm), UI_T2);
    }
}

/* The summary before submitting: one line per question. */
static void recap_block(lv_obj_t *parent, const knob_waiting_t *item)
{
    const int count = (int)item->question_count;
    for (int i = 0; i < count; ++i) {
        char answer[340];
        char header[96];
        picks_text(item, i, answer, sizeof(answer));
        snprintf(header, sizeof(header), "%.90s:", item->questions[i].header);
        const int32_t used = LV_MIN(ui_text_width(&UI_MD24, header, 0), 140);
        const ui_piece_t pieces[] = {
            { .font = &UI_MD24, .color = UI_T2, .text = header, .gap = 8, .max_width = 140 },
            { .font = &UI_MD24, .color = UI_T1, .text = answer, .max_width = (int16_t)(340 - used) },
        };
        ui_row(parent, CX, CX - (count - 1) * 16 + i * 32, pieces, 2);
    }
}

/* Where a detent in that direction leads. */
static void item_row(lv_obj_t *band, const knob_waiting_t *item, int direction, int position)
{
    if (position == 0) {
        turn_row(band, direction, TR(request), UI_T3);
        return;
    }
    const ui_item_t target = ui_item_at(item, position);
    const lv_color_t color = item_style(item, &target).full;
    const int question = ui_question_index(item);
    const char *mark = NULL;
    lv_color_t mark_color = UI_AMBER;
    if (ui_can_answer(item)) {
        if (ui_item_lock(item, &target) != UI_OPEN) {
            mark = UI_ICON_LOCK;
        } else if (target.kind == UI_ITEM_OPTION && item->is_question && item->questions[question].multi_select) {
            const bool picked = (ui_picks(item, question) >> target.index & 1) != 0;
            mark = picked ? UI_ICON_BOX_ON : UI_ICON_BOX;
            mark_color = picked ? UI_VIOLET : UI_T3;
        }
    }
    turn_row_marked(band, direction, mark, mark_color, item_label(&target), color);
}

static void draw_request(void)
{
    int index = 0;
    const knob_waiting_t *item = ui_find_request(g_ui.request, &index);
    if (item == NULL) {
        return;
    }
    const int count = ui_item_count(item);
    const bool answerable = ui_can_answer(item);
    const bool recap = answerable && item->is_question && ui_question_index(item) == (int)item->question_count;
    const knob_thread_t *thread = ui_find_thread(item->thread_id);
    if (g_ui.focus > count) {
        g_ui.focus = 0;
    }
    if (answerable) {
        item_ring(item, count);
    } else {
        option_ring(item, item->is_question ? item->questions[0].options : item->options, count);
    }
    if (g_ui.toast_until == 0) {
        request_header(item, thread);
    }

    lv_obj_t *band = container(s_layer);
    if (count > 0) {
        item_row(band, item, -1, (g_ui.focus + count) % (count + 1));
        item_row(band, item, 1, (g_ui.focus + 1) % (count + 1));
    }
    if (g_ui.focus > 0 && answerable) {
        const ui_item_t target = ui_item_at(item, g_ui.focus);
        item_pill(band, item, &target);
        item_hint(item, &target);
    } else if (recap) {
        recap_block(band, item);
        low_hint(TR(turn_to_send), UI_T2);
    } else if (g_ui.focus > 0) {
        const knob_option_t *option = ui_item_at(item, g_ui.focus).option;
        option_pill(band, item, option);
        const bool said = option->warning == NULL && option->description == NULL;
        ui_line(s_layer, 367, &UI_MD22, UI_T3, said ? TR(read_only) : TR(answer_on_computer), 264);
    } else {
        s_text_cut = answerable && item->is_question
                         ? !text_block(band, item->questions[ui_question_index(item)].question)
                         : !request_block(band, item);
        s_text_cut |= item->truncated;
        if (s_text_cut) {
            low_pill(UI_ICON_UP, TR(read_all), UI_AMBER, UI_AMBER);
        } else {
            low_pill(NULL, TR(later), UI_LINE, UI_T2);
        }
        /* With options, their line is there; the one in focus says to answer on the computer. */
        if (thread != NULL && thread->origin != NULL && !answerable && count == 0) {
            char where[64];
            snprintf(where, sizeof(where), TR(answer_in), thread->origin);
            const ui_piece_t pieces[] = {
                { .font = &UI_ICON20, .color = UI_T3, .text = UI_ICON_MONITOR, .gap = 8 },
                { .font = &UI_MD22, .color = UI_T3, .text = where },
            };
            ui_row(s_layer, CX, 322, pieces, 2);
        }
    }
    slide_in(band);
    request_dots(index, (int)g_ui.state->waiting_count);
    toast();
}

bool ui_views_detail_needed(void)
{
    return s_text_cut;
}

/* The request disappeared while you were looking at it. */
static void draw_resolved(void)
{
    ui_ring_arc(0, 360, UI_RING_RADIUS, 4, UI_LINE);
    icon_at(170, &UI_ICON52, UI_ICON_MONITOR, UI_T2);
    ui_line(s_layer, 252, &UI_SB32, UI_T1, TR(resolved), 0);
    if (g_ui.resolved_elsewhere) {
        ui_line(s_layer, 292, &UI_MD24, UI_T2, TR(resolved_where), 0);
    }
    ui_line(s_layer, 338, &UI_MD22, UI_T3, g_ui.resolved_text, 320);
}

static void closing_ring_cb(void *unused, int32_t half)
{
    (void)unused;
    ui_ring_clear();
    ui_ring_arc((float)(g_ui.sent_angle - half), (float)(g_ui.sent_angle + half), UI_RING_RADIUS, UI_RING_WIDTH,
                g_ui.sent_color);
    ui_ring_show();
}

/* The bridge has confirmed: the ring closes in the option's color. */
static void draw_sent(void)
{
    static const lv_point_precise_t CHECK[] = { { 14, 42 }, { 31, 59 }, { 70, 21 } };
    static int64_t s_closing_at;  /* also a handle for the animation */
    lv_obj_t *check = lv_line_create(s_layer);
    lv_line_set_points(check, CHECK, 3);
    lv_obj_set_pos(check, CX - 42, 176 - 42);
    lv_obj_set_style_line_width(check, 8, 0);
    lv_obj_set_style_line_rounded(check, true, 0);
    lv_obj_set_style_line_color(check, g_ui.sent_color, 0);
    ui_line(s_layer, 262, &UI_SB32, UI_T1, g_ui.sent_label, 330);
    ui_line(s_layer, 302, &UI_MD24, UI_T2, g_ui.sent_project, 300);
    ui_caption(s_layer, 344, NULL, TR(sent_caption), g_ui.sent_color);
    if (s_closing_at == g_ui.sent_at) {
        return;
    }
    s_closing_at = g_ui.sent_at;
    lv_anim_t anim;
    lv_anim_init(&anim);
    lv_anim_set_var(&anim, &s_closing_at);
    lv_anim_set_exec_cb(&anim, closing_ring_cb);
    lv_anim_set_values(&anim, 10, 180);
    lv_anim_set_duration(&anim, CLOSE_MS);
    lv_anim_set_path_cb(&anim, lv_anim_path_ease_out);
    lv_anim_start(&anim);
}

/* ------------------------------------------------------------------ Detail */

/* Adds a text to the reading window and returns the y of the next line. */
static int32_t detail_text(int32_t y, const ui_font_t *font, lv_color_t color, const char *text, int32_t left)
{
    bool fits;
    const int lines = ui_text_wrap(font, text, DETAIL_WIDTH - left, 100000, s_lines, sizeof(s_lines), &fits);
    if (lines > 0) {
        ui_block(s_detail, left, y + font->line_height / 2, font, color, s_lines, LV_TEXT_ALIGN_LEFT);
    }
    return y + lines * font->line_height;
}

static int32_t detail_options(int32_t y, const knob_waiting_t *item, const knob_option_t *options, size_t count)
{
    if (count == 0) {
        return y;
    }
    y = detail_text(y + 16, &UI_SB20, UI_T3, TR(options_caption), 0) + 4;
    for (size_t i = 0; i < count; ++i) {
        const style_t style = option_style(item, &options[i]);
        const char *note = options[i].warning != NULL ? options[i].warning : options[i].description;
        ui_block(s_detail, 0, y + UI_MD24.line_height / 2, &UI_ICON20, style.full,
                 style.icon[0] != '\0' ? style.icon : "•", LV_TEXT_ALIGN_LEFT);
        y = detail_text(y, &UI_MD24, UI_T1, option_label(&options[i]), 30);
        if (note != NULL) {
            y = detail_text(y, &UI_MD22, options[i].warning != NULL ? UI_AMBER : UI_T2, note, 30);
        }
        y += 6;
    }
    return y;
}

static void detail_position(void)
{
    const int32_t top = lv_obj_get_scroll_y(s_detail);
    const int32_t height = top + DETAIL_HEIGHT + lv_obj_get_scroll_bottom(s_detail);
    const float from = (float)LV_MAX(top, 0) / height;
    const float to = (float)(LV_MAX(top, 0) + DETAIL_HEIGHT) / height;
    ui_ring_clear();
    ui_ring_arc(50, 130, 222, 6, UI_TRACK);
    ui_ring_arc(50 + 80 * from, 50 + 80 * LV_MIN(to, 1.0f), 222, 6, UI_T2);
    ui_ring_show();

    char text[32];
    lv_obj_clean(s_detail_info);
    const bool at_end = ui_views_detail_at_end();
    if (at_end) {
        ui_detail_read(s_detail_print);
    }
    if (s_detail_unlocks) {
        const bool done = at_end || s_detail_done;
        const ui_piece_t pieces[] = {
            { .font = &UI_ICON20, .color = done ? UI_GREEN : UI_AMBER,
              .text = done ? UI_ICON_CHECK : UI_ICON_LOCK, .gap = 6 },
            { .font = &UI_MD22, .color = done ? UI_GREEN : UI_AMBER,
              .text = done ? TR(all_read) : TR(end_unlocks), .max_width = 250 },
        };
        s_detail_done |= at_end;
        ui_row(s_detail_info, CX, 364, pieces, 2);
    }
    if (at_end) {
        /* At the end the line number is no longer needed: what matters is how to go back to choosing. */
        ui_line(s_detail_info, 398, &UI_MD22, UI_T2, TR(tap_to_go_back), 0);
        return;
    }
    /* From the first to the last, while the window scrolls from the beginning to the end. */
    const int lines = (height + DETAIL_LINE - 1) / DETAIL_LINE;
    const int line = 1 + (lines - 1) * LV_MAX(top, 0) / (height - DETAIL_HEIGHT);
    snprintf(text, sizeof(text), TR(line_position), LV_MIN(line, lines - 1), lines);
    ui_line(s_detail_info, 398, &UI_SB20, UI_T3, text, 0);
}

static void detail_scrolled(lv_event_t *event)
{
    (void)event;
    detail_position();
}

static void fade(int32_t y, bool top)
{
    lv_obj_t *object = container(s_layer);
    lv_obj_set_size(object, DETAIL_WIDTH + 22, 30);
    lv_obj_set_pos(object, DETAIL_LEFT - 9, y);
    lv_obj_set_style_bg_opa(object, LV_OPA_COVER, 0);
    lv_obj_set_style_bg_color(object, UI_BLACK, 0);
    lv_obj_set_style_bg_grad_color(object, UI_BLACK, 0);
    lv_obj_set_style_bg_grad_dir(object, LV_GRAD_DIR_VER, 0);
    lv_obj_set_style_bg_main_opa(object, top ? LV_OPA_COVER : LV_OPA_TRANSP, 0);
    lv_obj_set_style_bg_grad_opa(object, top ? LV_OPA_TRANSP : LV_OPA_COVER, 0);
}

static void draw_detail(void)
{
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    if (item == NULL) {
        return;
    }
    const knob_thread_t *thread = ui_find_thread(item->thread_id);
    s_detail_print = knob_waiting_print(item);
    s_detail_unlocks = ui_reading_unlocks(item);
    s_detail_done = false;
    ui_caption(s_layer, 79, request_icon(item), request_word(item), request_color(item));
    snprintf(s_source, sizeof(s_source), "%s" SEPARATOR "%s", thread != NULL ? thread->project : "",
             thread != NULL ? thread->title : "");
    ui_line(s_layer, 109, &UI_MD22, UI_T2, s_source, 276);

    s_detail = container(s_layer);
    lv_obj_set_size(s_detail, DETAIL_WIDTH, DETAIL_HEIGHT);
    lv_obj_set_pos(s_detail, DETAIL_LEFT, DETAIL_TOP);
    /* LVGL can drag this window: ui_touch() passes it only the valid contacts. */
    lv_obj_add_flag(s_detail, LV_OBJ_FLAG_SCROLLABLE | LV_OBJ_FLAG_CLICKABLE);
    lv_obj_remove_flag(s_detail, LV_OBJ_FLAG_SCROLL_ELASTIC);
    lv_obj_set_scroll_dir(s_detail, LV_DIR_VER);
    lv_obj_set_scrollbar_mode(s_detail, LV_SCROLLBAR_MODE_OFF);

    int32_t y = 4;
    if (item->is_question && item->question_count > 0) {
        for (size_t i = 0; i < item->question_count; ++i) {
            const knob_question_t *question = &item->questions[i];
            if (item->question_count > 1) {
                y = detail_text(y + (i > 0 ? 20 : 0), &UI_SB20, UI_VIOLET, question->header, 0);
            }
            y = detail_text(y, &UI_MD24, UI_T1, question->question, 0);
            y = detail_options(y, item, question->options, question->option_count);
        }
    } else {
        const bool mono = is_command(item) || strncmp(item->kind, "file-", 5) == 0;
        if (strncmp(item->kind, "file-", 5) == 0 && strncmp(request_text(item), item->summary, strlen(item->summary)) != 0) {
            y = detail_text(y, &UI_MONO24, UI_T1, item->summary, 0) + 12;  /* the path always comes first */
        }
        const char *text = mono ? command_text(request_text(item)) : request_text(item);
        y = detail_text(y, mono ? &UI_MONO24 : &UI_MD24, UI_T1, text, 0);
        if (item->reason != NULL) {
            y = detail_text(y + 12, &UI_MD24, UI_T2, item->reason, 0);
        }
        y = detail_options(y, item, item->options, item->option_count);
    }
    if (item->truncated) {
        y = detail_text(y + 12, &UI_MD24, UI_AMBER, TR(text_continues), 0);
    }
    /* A margin at the bottom, so that the last line gets out of the fade. */
    lv_obj_t *end = container(s_detail);
    lv_obj_set_size(end, 1, 24);
    lv_obj_set_pos(end, 0, y);

    fade(DETAIL_TOP, true);
    fade(DETAIL_TOP + DETAIL_HEIGHT - 30, false);
    s_detail_info = container(s_layer);
    lv_obj_update_layout(s_detail);
    detail_position();
    lv_obj_add_event_cb(s_detail, detail_scrolled, LV_EVENT_SCROLL, NULL);
}

static void scroll_cb(void *object, int32_t value)
{
    lv_obj_scroll_to_y(object, value, LV_ANIM_OFF);
}

bool ui_views_scroll(int pixels)
{
    if (s_detail == NULL) {
        return false;
    }
    const int32_t top = lv_obj_get_scroll_y(s_detail);
    const int32_t bottom = top + lv_obj_get_scroll_bottom(s_detail);
    const int32_t target = LV_CLAMP(0, top + pixels, bottom);
    if (target == top) {
        return false;
    }
    lv_anim_t anim;
    lv_anim_init(&anim);
    lv_anim_set_var(&anim, s_detail);
    lv_anim_set_exec_cb(&anim, scroll_cb);
    lv_anim_set_values(&anim, top, target);
    lv_anim_set_duration(&anim, SCROLL_MS);
    lv_anim_set_path_cb(&anim, lv_anim_path_ease_out);
    lv_anim_start(&anim);
    return true;
}

bool ui_views_detail_at_top(void)
{
    return s_detail == NULL || lv_obj_get_scroll_y(s_detail) <= 0;
}

bool ui_views_detail_at_end(void)
{
    return s_detail != NULL && lv_obj_get_scroll_bottom(s_detail) <= 0;
}

/* ------------------------------------------------------------------ Thread */

static void draw_thread(void)
{
    const knob_thread_t *thread = ui_open_thread();
    if (thread == NULL) {
        return;
    }
    const knob_thread_status_t status = ui_thread_status(thread);
    const style_t style = status_style(status);
    ui_ring_arc(0, 360, UI_RING_RADIUS, status == KNOB_THREAD_IDLE ? UI_IDLE_WIDTH : UI_RING_WIDTH, style.dim);
    if (g_ui.toast_until == 0) {
        ui_caption(s_layer, 79, style.icon[0] != '\0' ? style.icon : NULL, status_word(status), style.full);
        ui_line(s_layer, 114, &UI_SB32, UI_T1, thread->project, 300);
    }
    centered_block(s_layer, 176, &UI_MD28, UI_T2, thread->title, 330, 2);
    /* Just finished, what matters is how long it lasted; idle, since when. */
    char time[24] = "";
    if (status == KNOB_THREAD_IDLE || thread->duration_s < 0) {
        (void)since_text(thread->since, time, sizeof(time));
    } else if (thread->duration_s >= 60) {
        snprintf(time, sizeof(time), TR(lasted_minutes), thread->duration_s / 60);
    } else {
        snprintf(time, sizeof(time), TR(lasted_seconds), thread->duration_s);
    }
    agent_line(240, thread, time, 380);
    const char *message = thread->status_detail != NULL ? thread->status_detail : thread->last_message;
    if (message != NULL) {
        centered_block(s_layer, 296, &UI_MD22, UI_T2, message, 360, 2);
    }
    if (status == KNOB_THREAD_DONE || status == KNOB_THREAD_ERROR) {
        low_pill(NULL, TR(seen), style.full, style.full);
    } else if (g_ui.stopping == g_ui.thread) {
        low_pill(NULL, TR(stopping), UI_LINE, UI_T2);
    } else if (ui_can_stop(thread)) {
        low_pill(NULL, TR(stop), UI_AMBER, g_ui.holding ? UI_T1 : UI_AMBER);
        ui_line(s_layer, 411, &UI_SB20, UI_T3, TR(hold), 170);
    }
    toast();
}

/* ------------------------------------------------------------------ Settings */

static const char *setting_icon(ui_setting_t setting)
{
    static const char *const ICONS[] = {
        UI_ICON_MOON, UI_ICON_SPEAKER, UI_ICON_SUN, UI_ICON_SCREEN, UI_ICON_MOON, UI_ICON_MOON, UI_ICON_MOON,
        UI_ICON_INFO,
    };
    return ICONS[setting];
}

static void setting_value_text(ui_setting_t setting, char *out, size_t size)
{
    const int value = ui_setting_value(setting);
    switch (setting) {
    case SETTING_DND:
        snprintf(out, size, "%s", TR(dnd_values)[value]);
        break;
    case SETTING_ALWAYS_ON:
    case SETTING_NIGHT:
        snprintf(out, size, "%s", TR(off_on)[value != 0]);
        break;
    case SETTING_NIGHT_FROM:
    case SETTING_NIGHT_TO:
        half_hour_text(value, out, size);
        break;
    case SETTING_INFO:
        out[0] = '\0';
        break;
    default:
        snprintf(out, size, "%d", value);
        break;
    }
}

static void setting_row(lv_obj_t *band, int direction)
{
    const ui_setting_t setting = (ui_setting_t)((g_ui.setting + direction + SETTING_COUNT) % SETTING_COUNT);
    char value[24];
    char text[64];
    setting_value_text(setting, value, sizeof(value));
    snprintf(text, sizeof(text), "%s%s%s", TR(settings)[setting], value[0] != '\0' ? SEPARATOR : "", value);
    turn_row(band, direction, text, UI_T3);
}

static void draw_settings(void)
{
    const float step = 360.0f / SETTING_COUNT;
    for (int i = 0; i < SETTING_COUNT; ++i) {
        const bool focus = i == (int)g_ui.setting;
        ui_ring_arc(i * step + 3.4f, (i + 1) * step - 3.4f, focus ? UI_FOCUS_RADIUS : UI_RING_RADIUS,
                    focus ? UI_FOCUS_WIDTH : UI_RING_WIDTH, focus ? UI_T1 : UI_LINE);
    }
    if (g_ui.toast_until == 0) {
        ui_caption(s_layer, 79, UI_ICON_SLIDERS, TR(settings_caption), UI_T2);
    }
    lv_obj_t *band = container(s_layer);
    setting_row(band, -1);
    setting_row(band, 1);
    pill(band, CX, 360, 132, 34, UI_PANEL, UI_T2, 2);
    const ui_piece_t label[] = {
        { .font = &UI_ICON30, .color = UI_T2, .text = setting_icon(g_ui.setting), .gap = 12 },
        { .font = &UI_SB32, .color = UI_T1, .text = TR(settings)[g_ui.setting] },
    };
    char value[24];
    setting_value_text(g_ui.setting, value, sizeof(value));
    ui_row(band, CX, value[0] != '\0' ? CX - 20 : CX, label, 2);
    if (g_ui.setting == SETTING_VOLUME || g_ui.setting == SETTING_BRIGHTNESS) {
        snprintf(value, sizeof(value), TR(level), ui_setting_value(g_ui.setting));
    }
    ui_line(band, CX + 28, &UI_MD24, UI_T2, value, 0);
    slide_in(band);
    ui_line(s_layer, 367, &UI_MD22, UI_T2, g_ui.setting == SETTING_INFO ? TR(tap_to_open) : TR(tap_to_adjust), 0);
    toast();
}

static void draw_adjust(void)
{
    const int minimum = g_ui.setting == SETTING_BRIGHTNESS ? 1 : 0;
    const int maximum = ui_setting_max(g_ui.setting);
    const float fraction = (float)(g_ui.adjust - minimum) / (maximum - minimum);
    char text[24];
    ui_ring_arc(225, 495, UI_RING_RADIUS, UI_RING_WIDTH, UI_TRACK);
    ui_ring_arc(225, 225 + 270 * fraction, UI_RING_RADIUS, UI_RING_WIDTH, UI_T1);
    ui_caption(s_layer, 108, NULL, TR(adjust_captions)[g_ui.setting], UI_T2);
    if (g_ui.setting == SETTING_VOLUME || g_ui.setting == SETTING_BRIGHTNESS) {
        snprintf(text, sizeof(text), "%d", g_ui.adjust);
        ui_line(s_layer, 214, &UI_SB150, UI_T1, text, 0);
    } else if (g_ui.setting == SETTING_NIGHT_FROM || g_ui.setting == SETTING_NIGHT_TO) {
        half_hour_text(g_ui.adjust, text, sizeof(text));
        ui_line(s_layer, 216, &UI_MD108, UI_T1, text, 0);
    } else {
        ui_line(s_layer, 214, &UI_SB32, UI_T1,
                g_ui.setting == SETTING_DND ? TR(dnd_values)[g_ui.adjust] : TR(off_on)[g_ui.adjust != 0], 0);
    }
    ui_line(s_layer, 318, &UI_MD24, UI_T2, TR(turn_to_adjust), 0);
    ui_line(s_layer, 352, &UI_MD22, UI_T3, TR(tap_to_confirm), 0);
}

static void draw_info(void)
{
    ui_ring_arc(0, 360, UI_RING_RADIUS, 2, UI_TRACK);
    ui_caption(s_layer, 79, UI_ICON_INFO, TR(info_caption), UI_T2);
    const struct {
        const char *name;
        const char *value;
    } rows[] = {
        { "Wi-Fi", g_ui.info.ssid },
        { TR(info_address), g_ui.info.address },
        { TR(info_bridge), g_ui.link == UI_LINK_OK ? g_ui.info.bridge : TR(not_connected) },
        { "Firmware", g_ui.info.firmware },
    };
    for (int i = 0; i < 4; ++i) {
        const ui_piece_t pieces[] = {
            { .font = &UI_MD24, .color = UI_T3, .text = rows[i].name, .gap = 10 },
            { .font = &UI_MD24, .color = UI_T1, .text = rows[i].value[0] != '\0' ? rows[i].value : "—", .max_width = 250 },
        };
        ui_row(s_layer, CX, 164 + i * 46, pieces, 2);
    }
    ui_line(s_layer, 373, &UI_MD22, UI_T3, TR(tap_to_go_back), 0);
}

/* ------------------------------------------------------------------ connection */

static void last_state_lines(void)
{
    if (g_ui.state == NULL) {
        return;
    }
    char clock[8];
    char text[48];
    const int waiting = ui_count_threads(KNOB_THREAD_WAITING);
    if (clock_text(g_ui.state_at, clock, sizeof(clock))) {
        snprintf(text, sizeof(text), waiting > 0 ? TR(last_update_with) : TR(last_update), clock);
        ui_line(s_layer, 318, &UI_MD22, UI_T3, text, 330);
    }
    if (waiting > 0) {
        snprintf(text, sizeof(text), TR(still_waiting), waiting);
        ui_line(s_layer, 346, &UI_MD22, UI_T2, text, 0);
    }
}

/* A text with the name of a program in it, or the one that does without it. */
static const char *with_program(char *out, size_t size, const char *format, const char *unnamed)
{
    const char *name = g_ui.state->source_name;
    if (name == NULL || name[0] == '\0') {
        return unnamed;
    }
    snprintf(out, size, format, name);
    return out;
}

static void problem(const char *icon, const char *title, const char *detail, lv_color_t ring)
{
    char clock[8];
    ui_ring_dashed(0, 360, UI_RING_RADIUS, 6, ring, 4, 3.2f);
    if (clock_text(g_ui.now, clock, sizeof(clock))) {
        ui_line(s_layer, 92, &UI_MD24, UI_T3, clock, 0);
    }
    icon_at(150, &UI_ICON52, icon, UI_T2);
    ui_line(s_layer, 222, &UI_SB32, UI_T1, title, TITLE_WIDTH);
    centered_block(s_layer, 264, &UI_MD22, UI_T2, detail, 370, 1);
}

static void boot_turn_cb(void *unused, int32_t angle)
{
    (void)unused;
    ui_ring_clear();
    ui_ring_arc(0, 360, UI_RING_RADIUS, 2, UI_TRACK);
    ui_ring_arc(angle, angle + 75, UI_RING_RADIUS, 6, UI_T2);
    ui_ring_show();
}

static void draw_boot(void)
{
    static int s_boot;  /* only a handle for the animation */
    char text[64];
    if (lv_anim_get(&s_boot, boot_turn_cb) == NULL) {
        lv_anim_t anim;
        lv_anim_init(&anim);
        lv_anim_set_var(&anim, &s_boot);
        lv_anim_set_exec_cb(&anim, boot_turn_cb);
        lv_anim_set_values(&anim, 0, 360);
        lv_anim_set_duration(&anim, BOOT_TURN_MS);
        lv_anim_set_repeat_count(&anim, LV_ANIM_REPEAT_INFINITE);
        lv_anim_start(&anim);
    }
    if (g_ui.link == UI_LINK_WIFI) {
        snprintf(text, sizeof(text), TR(joining_wifi), g_ui.info.ssid);
    } else {
        snprintf(text, sizeof(text), "%s", TR(joining_bridge));
    }
    ui_line(s_layer, 222, &UI_SB32, UI_T1, "agent-knob", 0);
    ui_line(s_layer, 264, &UI_MD24, UI_T2, text, 370);
    snprintf(text, sizeof(text), TR(firmware), g_ui.info.firmware);
    ui_line(s_layer, 318, &UI_SB20, UI_T3, text, 0);
}

static bool booting(void)
{
    const bool searching = g_ui.link == UI_LINK_WIFI || g_ui.link == UI_LINK_BRIDGE || g_ui.link == UI_LINK_OK;
    return g_ui.state == NULL && searching && g_ui.now < BOOT_MS;
}

static void draw_link(void)
{
    char looking[64];
    char detail[112];
    char retry[48] = "";
    const int64_t wait = (g_ui.link_retry_at - g_ui.now + SECOND - 1) / SECOND;
    if (g_ui.link_retry_at != 0 && wait > 0) {
        const size_t length = (size_t)snprintf(retry, sizeof(retry), "%s", SEPARATOR);
        snprintf(retry + length, sizeof(retry) - length, TR(retry), (int)wait);
    }
    switch (g_ui.link) {
    case UI_LINK_UNCONFIGURED:
        problem(UI_ICON_PLUG, TR(setup_title), TR(setup_detail), UI_LINE);
        break;
    case UI_LINK_FAILED:
        problem(UI_ICON_WIFI_OFF, TR(failed_title), TR(failed_detail), UI_RED_DIM);
        break;
    case UI_LINK_WIFI:
        snprintf(looking, sizeof(looking), TR(wifi_detail), g_ui.info.ssid);
        snprintf(detail, sizeof(detail), "%s%s", looking, retry);
        problem(UI_ICON_WIFI_OFF, TR(wifi_title), detail, UI_LINE);
        break;
    case UI_LINK_BAD_KEY:
        problem(UI_ICON_LOCK, TR(key_title), TR(key_detail), UI_RED_DIM);
        break;
    case UI_LINK_BAD_PROTOCOL:
        problem(UI_ICON_WARN, TR(version_title), TR(version_detail), UI_RED_DIM);
        break;
    default:
        snprintf(detail, sizeof(detail), "%s%s", g_ui.info.bridge[0] != '\0' ? g_ui.info.bridge : TR(bridge_detail),
                 retry);
        problem(UI_ICON_UNLINK, TR(bridge_title), detail, UI_LINE);
        break;
    }
    last_state_lines();
}

/* The bridge is there but the agents' program isn't: the state is old. */
static void draw_source_offline(void)
{
    char clock[8];
    char text[96];
    thread_ring(RING_STALE, 0);
    if (clock_text(g_ui.state_at, clock, sizeof(clock))) {
        snprintf(text, sizeof(text), TR(source_caption), clock);
        ui_caption(s_layer, 92, NULL, text, UI_T3);
    }
    icon_at(150, &UI_ICON52, UI_ICON_MONITOR, UI_T2);
    ui_line(s_layer, 222, &UI_SB32, UI_T1,
            with_program(text, sizeof(text), TR(source_title), TR(source_title_unnamed)), TITLE_WIDTH);
    ui_line(s_layer, 264, &UI_MD22, UI_T2,
            with_program(text, sizeof(text), TR(source_detail), TR(source_detail_unnamed)), TITLE_WIDTH);
    counts_row(318, false);
}

/* ------------------------------------------------------------------ dimmed screen */

static void draw_dim(bool problem_shown)
{
    /* Every minute the drawing moves a little, so as not to always wear out the same pixels. */
    static const int8_t STEPS[9][2] = {
        { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 },
    };
    const int minute = (int)(g_ui.now / MINUTE);
    lv_obj_set_pos(s_layer, STEPS[minute % 9][0] * 4, STEPS[minute % 9][1] * 4);
    const int swing = minute % 12;
    const float rotation = (float)((swing < 6 ? swing : 12 - swing) * 2 - 6);

    char clock[8];
    const bool has_clock = clock_text(g_ui.now, clock, sizeof(clock));
    const int waiting = problem_shown ? 0 : ui_count_threads(KNOB_THREAD_WAITING);
    if (problem_shown) {
        ui_ring_dashed(rotation + 6, rotation + 366, 224, 4, UI_LINE, 4, 3.2f);
    } else {
        thread_ring(RING_THIN, rotation);
    }
    if (ui_quiet()) {
        icon_at(100, &UI_ICON24, UI_ICON_MOON, UI_T3);
    }
    if (waiting > 0) {
        char number[12];
        snprintf(number, sizeof(number), "%d", waiting);
        ui_line(s_layer, 204, &UI_SB150, UI_AMBER_DIM, number, 0);
        if (has_clock) {
            ui_line(s_layer, 318, &UI_MD28, UI_T3, clock, 0);
        }
    } else if (has_clock) {
        ui_line(s_layer, 226, &UI_MD108, UI_CLOCK_DIM, clock, 0);
    }
}

/* ------------------------------------------------------------------ entry point */

void ui_views_create(lv_obj_t *screen)
{
    s_screen = screen;
    lv_obj_remove_style_all(screen);
    lv_obj_set_style_bg_color(screen, UI_BLACK, 0);
    lv_obj_set_style_bg_opa(screen, LV_OPA_COVER, 0);
    lv_obj_remove_flag(screen, LV_OBJ_FLAG_CLICKABLE | LV_OBJ_FLAG_SCROLLABLE);
    ui_ring_create(screen);
    s_layer = container(screen);
}

void ui_views_render(void)
{
    const bool detail = g_ui.view == VIEW_DETAIL && g_ui.screen == SCREEN_ACTIVE;
    if (detail && s_detail != NULL && s_detail_request == g_ui.request) {
        return;  /* the text you are reading doesn't move if a new state arrives */
    }
    if (g_ui.view != VIEW_SENT) {
        lv_anim_delete(NULL, closing_ring_cb);
    }
    const bool boot = booting();
    if (!boot || g_ui.screen != SCREEN_ACTIVE) {
        lv_anim_delete(NULL, boot_turn_cb);
        ui_ring_clear();
    }
    lv_obj_clean(s_layer);
    lv_obj_set_pos(s_layer, 0, 0);
    s_detail = NULL;
    s_detail_info = NULL;
    s_text_cut = false;

    const bool unpaired = g_ui.state != NULL && g_ui.state->source == KNOB_SOURCE_UNPAIRED;
    const bool link_problem = ui_link_problem() || unpaired || g_ui.state == NULL;
    if (g_ui.screen == SCREEN_OFF) {
        /* nothing: black screen */
    } else if (g_ui.screen == SCREEN_DIM) {
        draw_dim(link_problem);
    } else if (detail) {
        s_detail_request = g_ui.request;
        draw_detail();
        return;  /* the ring follows the scrolling */
    } else if (g_ui.view == VIEW_SETTINGS || g_ui.view == VIEW_ADJUST || g_ui.view == VIEW_INFO) {
        lv_anim_delete(NULL, boot_turn_cb);
        ui_ring_clear();
        g_ui.view == VIEW_SETTINGS ? draw_settings() : g_ui.view == VIEW_ADJUST ? draw_adjust() : draw_info();
    } else if (boot) {
        draw_boot();
        return;  /* the animation moves the ring */
    } else if (ui_link_problem() || g_ui.state == NULL) {
        draw_link();
    } else if (g_ui.view == VIEW_REQUEST) {
        draw_request();
    } else if (g_ui.view == VIEW_SENT) {
        draw_sent();
        return;  /* the animation moves the ring */
    } else if (g_ui.view == VIEW_RESOLVED) {
        draw_resolved();
    } else if (g_ui.view == VIEW_THREAD) {
        draw_thread();
    } else if (unpaired) {
        char title[96];
        problem(UI_ICON_UNLINK, with_program(title, sizeof(title), TR(unpaired_title), TR(unpaired_title_unnamed)),
                TR(unpaired_detail), UI_LINE);
    } else if (g_ui.state->source == KNOB_SOURCE_OFFLINE && g_ui.selection < 0) {
        draw_source_offline();
    } else {
        draw_dial();
    }
    ui_ring_show();
}
