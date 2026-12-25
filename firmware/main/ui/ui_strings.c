#include "ui_strings.h"

#include <stddef.h>
#include <string.h>

static const ui_strings_t *const TABLES[UI_LANGUAGE_COUNT] = {
    [UI_LANGUAGE_EN] = &UI_STRINGS_EN,
};

const ui_strings_t *g_strings = &UI_STRINGS_EN;

void ui_strings_select(ui_language_t language)
{
    if (language < UI_LANGUAGE_COUNT) {
        g_strings = TABLES[language];
    }
}

/* The type of the next placeholder ('d', 's'…), or 0 if there are no more. "%%" doesn't count. */
static char next_placeholder(const char **text)
{
    while ((*text = strchr(*text, '%')) != NULL) {
        ++*text;
        if (**text != '%') {
            return *(*text)++;
        }
        ++*text;
    }
    return '\0';
}

static int same_placeholders(const char *text, const char *reference)
{
    char kind;
    do {
        kind = text != NULL ? next_placeholder(&text) : '\0';
        const char expected = reference != NULL ? next_placeholder(&reference) : '\0';
        if (kind != expected) {
            return 0;
        }
    } while (kind != '\0');
    return 1;
}

int ui_strings_check(ui_language_t language)
{
    _Static_assert(sizeof(ui_strings_t) % sizeof(const char *) == 0, "texts only");
    const char *const *texts = (const char *const *)TABLES[language];
    const char *const *reference = (const char *const *)&UI_STRINGS_EN;
    int wrong = 0;
    for (size_t i = 0; i < sizeof(ui_strings_t) / sizeof(const char *); ++i) {
        wrong += texts[i] == NULL || texts[i][0] == '\0' || !same_placeholders(texts[i], reference[i]);
    }
    return wrong;
}
