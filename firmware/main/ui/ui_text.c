#include "ui_text.h"

#include <string.h>
#include "lvgl_private.h"

#define ELLIPSIS "…"

static int32_t width_of(const ui_font_t *font, const char *text, size_t length, int32_t letter_space)
{
    const lv_text_attributes_t attributes = {
        .letter_space = letter_space,
        .max_width = LV_COORD_MAX,
        .text_flags = LV_TEXT_FLAG_NONE,
    };
    return lv_text_get_width(text, (uint32_t)length, font->font, &attributes);
}

int32_t ui_text_width(const ui_font_t *font, const char *text, int32_t letter_space)
{
    return width_of(font, text, strlen(text), letter_space);
}

/* Start of the UTF-8 character that precedes offset. */
static size_t previous(const char *text, size_t offset)
{
    do {
        --offset;
    } while (offset > 0 && ((unsigned char)text[offset] & 0xC0) == 0x80);
    return offset;
}

static size_t next(const char *text, size_t offset)
{
    do {
        ++offset;
    } while (((unsigned char)text[offset] & 0xC0) == 0x80);
    return offset;
}

static void put(char *out, size_t size, size_t *length, const char *text, size_t count)
{
    if (*length + count < size) {
        memcpy(out + *length, text, count);
        *length += count;
    }
    out[*length] = '\0';
}

/* How many bytes of text fit in width while leaving room for the dots. */
static size_t clip_length(const ui_font_t *font, const char *text, size_t length, int32_t width)
{
    const int32_t available = width - ui_text_width(font, ELLIPSIS, 0);
    while (length > 0 && width_of(font, text, length, 0) > available) {
        length = previous(text, length);
    }
    while (length > 0 && text[length - 1] == ' ') {
        --length;
    }
    return length;
}

void ui_text_fit(const ui_font_t *font, const char *text, int32_t width, char *out, size_t size)
{
    size_t length = 0;
    size_t total = strlen(text);
    if (total < size && width_of(font, text, total, 0) <= width) {
        put(out, size, &length, text, total);
        return;
    }
    if (total > size - sizeof(ELLIPSIS)) {
        total = previous(text, size - sizeof(ELLIPSIS));
    }
    put(out, size, &length, text, clip_length(font, text, total, width));
    put(out, size, &length, ELLIPSIS, strlen(ELLIPSIS));
}

void ui_text_fit_middle(const ui_font_t *font, const char *text, int32_t width, char *out, size_t size)
{
    size_t length = 0;
    const size_t total = strlen(text);
    if (total < size && width_of(font, text, total, 0) <= width) {
        put(out, size, &length, text, total);
        return;
    }
    /* Beginning and end grow in turn as long as they fit: the end keeps the extension. */
    size_t head = 0;
    size_t tail = total;
    int32_t used = ui_text_width(font, ELLIPSIS, 0);
    for (bool from_tail = true; head < tail; from_tail = !from_tail) {
        size_t edge = from_tail ? previous(text, tail) : next(text, head);
        int32_t added = from_tail ? width_of(font, text + edge, tail - edge, 0)
                                  : width_of(font, text + head, edge - head, 0);
        if (used + added > width || head + (total - tail) + sizeof(ELLIPSIS) + 8 > size) {
            break;
        }
        used += added;
        if (from_tail) {
            tail = edge;
        } else {
            head = edge;
        }
    }
    put(out, size, &length, text, head);
    put(out, size, &length, ELLIPSIS, strlen(ELLIPSIS));
    put(out, size, &length, text + tail, total - tail);
}

void ui_text_fit_folder(const ui_font_t *font, const char *folder, int32_t width, char *out, size_t size)
{
    size_t length = strlen(folder);
    if (length < size && width_of(font, folder, length, 0) <= width) {
        memcpy(out, folder, length + 1);
        return;
    }
    /* The last folder always stays; in front of it stay as many folders as possible. */
    size_t tail = length > 0 && folder[length - 1] == '/' ? length - 1 : length;
    while (tail > 0 && folder[tail - 1] != '/') {
        --tail;
    }
    const int32_t fixed = ui_text_width(font, ELLIPSIS "/", 0) + width_of(font, folder + tail, length - tail, 0);
    size_t head = tail;
    do {
        do {
            head = head > 0 ? head - 1 : 0;
        } while (head > 0 && folder[head - 1] != '/');
    } while (head > 0 && fixed + width_of(font, folder, head, 0) > width);
    if (head == 0 || head + (length - tail) + sizeof(ELLIPSIS "/") > size) {
        ui_text_fit_middle(font, folder, width, out, size);
        return;
    }
    length = 0;
    put(out, size, &length, folder, head);
    put(out, size, &length, ELLIPSIS "/", strlen(ELLIPSIS "/"));
    put(out, size, &length, folder + tail, strlen(folder + tail));
}

/* LVGL wraps after the last useful character that fits, whether a space or a hyphen. If the line
 * ends in the middle of a word ("--" of "--coverage") and there is a space in the second half,
 * it goes back to that. */
static size_t prefer_space(const char *text, size_t count, size_t remaining)
{
    if (count >= remaining || strchr(" \n", text[count - 1]) != NULL || text[count] == ' ') {
        return count;
    }
    for (size_t i = count - 1; i > count / 2; --i) {
        if (text[i] == ' ') {
            return i + 1;
        }
    }
    return count;
}

int ui_text_wrap(const ui_font_t *font, const char *text, int32_t width, int max_lines, char *out,
                 size_t size, bool *fits)
{
    lv_text_attributes_t attributes = {
        .max_width = width,
        .text_flags = LV_TEXT_FLAG_NONE,
    };
    size_t length = 0;
    int lines = 0;
    size_t remaining = strlen(text);
    out[0] = '\0';
    *fits = true;
    while (remaining > 0 && lines < max_lines) {
        size_t count = lv_text_get_next_line(text, (uint32_t)remaining, font->font, NULL, &attributes);
        if (count == 0) {
            break;
        }
        count = prefer_space(text, count, remaining);
        const bool cut = lines == max_lines - 1 && count < remaining;
        size_t visible = count;
        while (visible > 0 && strchr(" \r\n", text[visible - 1]) != NULL) {
            --visible;
        }
        if (lines > 0) {
            put(out, size, &length, "\n", 1);
        }
        if (cut) {
            put(out, size, &length, text, clip_length(font, text, visible, width));
            put(out, size, &length, ELLIPSIS, strlen(ELLIPSIS));
            *fits = false;
        } else {
            put(out, size, &length, text, visible);
        }
        text += count;
        remaining -= count;
        ++lines;
    }
    return lines;
}

int32_t ui_block_width(const ui_font_t *font, const char *lines)
{
    int32_t widest = 0;
    while (true) {
        size_t length = strcspn(lines, "\n");
        int32_t width = width_of(font, lines, length, 0);
        widest = width > widest ? width : widest;
        if (lines[length] == '\0') {
            return widest;
        }
        lines += length + 1;
    }
}

/* y of the label's top corner so that the first line is centered on center. */
static int32_t top_for(const ui_font_t *font, int32_t center)
{
    const int32_t baseline = center + (font->size * font->baseline + 50) / 100;
    return baseline - (font->font->line_height - font->font->base_line);
}

static lv_obj_t *label(lv_obj_t *parent, const ui_font_t *font, lv_color_t color, const char *text,
                       int32_t letter_space)
{
    lv_obj_t *object = lv_label_create(parent);
    lv_obj_set_style_text_font(object, font->font, 0);
    lv_obj_set_style_text_color(object, color, 0);
    lv_obj_set_style_text_letter_space(object, letter_space, 0);
    lv_label_set_text(object, text);
    return object;
}

void ui_row(lv_obj_t *parent, int32_t x, int32_t y, const ui_piece_t *pieces, size_t count)
{
    char texts[4][256];
    int32_t widths[4];
    int32_t total = 0;
    count = count > 4 ? 4 : count;
    for (size_t i = 0; i < count; ++i) {
        const ui_piece_t *piece = &pieces[i];
        ui_text_fit(piece->font, piece->text, piece->max_width ? piece->max_width : LV_COORD_MAX, texts[i],
                    sizeof(texts[i]));
        widths[i] = ui_text_width(piece->font, texts[i], piece->letter_space);
        total += widths[i] + (i + 1 < count ? piece->gap : 0);
    }
    x -= total / 2;
    for (size_t i = 0; i < count; ++i) {
        const ui_piece_t *piece = &pieces[i];
        lv_obj_t *object = label(parent, piece->font, piece->color, texts[i], piece->letter_space);
        lv_obj_set_pos(object, x, top_for(piece->font, y));
        x += widths[i] + piece->gap;
    }
}

void ui_line(lv_obj_t *parent, int32_t y, const ui_font_t *font, lv_color_t color, const char *text,
             int32_t max_width)
{
    const ui_piece_t piece = { .font = font, .color = color, .text = text, .max_width = (int16_t)max_width };
    ui_row(parent, 233, y, &piece, 1);
}

void ui_caption(lv_obj_t *parent, int32_t y, const char *icon, const char *text, lv_color_t color)
{
    const ui_piece_t pieces[] = {
        { .font = &UI_ICON20, .color = color, .text = icon ? icon : "", .gap = icon ? 8 : 0 },
        { .font = &UI_SB20, .color = color, .text = text, .letter_space = 2 },
    };
    ui_row(parent, 233, y, pieces, 2);
}

/* "<U+XXXX>": length of the marker, or 0 if text doesn't begin like that. */
static size_t marker_length(const char *text)
{
    if (strncmp(text, "<U+", 3) != 0) {
        return 0;
    }
    size_t digits = strspn(text + 3, "0123456789ABCDEF");
    return digits >= 4 && digits <= 6 && text[3 + digits] == '>' ? digits + 4 : 0;
}

/* Rewrites the markers of the invisible characters in amber, on top of the text. */
static void highlight_markers(lv_obj_t *parent, int32_t x, int32_t first_y, const ui_font_t *font,
                              const char *lines, lv_text_align_t align)
{
    for (int row = 0;; ++row) {
        const size_t length = strcspn(lines, "\n");
        int32_t left = align == LV_TEXT_ALIGN_LEFT ? x : x - width_of(font, lines, length, 0) / 2;
        for (size_t i = 0; i < length; ++i) {
            const size_t marker = marker_length(lines + i);
            if (marker > 0 && i + marker <= length) {
                char text[16];
                memcpy(text, lines + i, marker);
                text[marker] = '\0';
                lv_obj_t *object = label(parent, font, UI_AMBER, text, 0);
                lv_obj_set_pos(object, left + width_of(font, lines, i, 0),
                               top_for(font, first_y + row * font->line_height));
                lv_obj_set_style_bg_color(object, UI_BLACK, 0);
                lv_obj_set_style_bg_opa(object, LV_OPA_COVER, 0);
                i += marker - 1;
            }
        }
        if (lines[length] == '\0') {
            return;
        }
        lines += length + 1;
    }
}

void ui_block(lv_obj_t *parent, int32_t x, int32_t first_y, const ui_font_t *font, lv_color_t color,
              const char *lines, lv_text_align_t align)
{
    lv_obj_t *object = label(parent, font, color, lines, 0);
    lv_obj_set_style_text_align(object, align, 0);
    lv_obj_set_style_text_line_space(object, font->line_height - font->font->line_height, 0);
    /* The lines are already cut: the generous width avoids a second wrap. */
    const int32_t width = ui_block_width(font, lines) + 8;
    lv_obj_set_width(object, width);
    lv_obj_set_pos(object, align == LV_TEXT_ALIGN_LEFT ? x : x - width / 2, top_for(font, first_y));
    if (strstr(lines, "<U+") != NULL) {
        highlight_markers(parent, x, first_y, font, lines, align);
    }
}
