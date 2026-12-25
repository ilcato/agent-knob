/* The state of the interface, shared by ui.c (which changes it) and ui_views.c (which draws it). */
#pragma once

#include "ui.h"
#include "ui_strings.h"
#include "ui_theme.h"

#define SECOND 1000LL
#define MINUTE (60 * SECOND)
#define HOUR   (60 * MINUTE)

#define TOAST_WIDTH 196  /* text of a toast, in UI_MD22 */

typedef enum {
    VIEW_DIAL,
    VIEW_REQUEST,
    VIEW_DETAIL,
    VIEW_SENT,      /* "Sent" */
    VIEW_RESOLVED,  /* "Already answered on another device" */
    VIEW_THREAD,
    VIEW_SETTINGS,
    VIEW_ADJUST,
    VIEW_INFO,
} ui_view_t;

typedef enum { SCREEN_ACTIVE, SCREEN_DIM, SCREEN_OFF } ui_screen_t;

typedef enum {
    SETTING_DND,
    SETTING_VOLUME,
    SETTING_BRIGHTNESS,
    SETTING_ALWAYS_ON,
    SETTING_NIGHT,
    SETTING_NIGHT_FROM,
    SETTING_NIGHT_TO,
    SETTING_INFO,
    SETTING_COUNT,
} ui_setting_t;

#define HALF_HOURS 48  /* in a day */

typedef enum { DND_OFF, DND_HOUR, DND_MORNING, DND_ON, DND_COUNT } ui_dnd_t;

typedef struct {
    uint64_t id;  /* 0 = free slot */
    int64_t arrived;
    int64_t snoozed_until;   /* 0 if it is not postponed */
    int64_t next_reminder;   /* 0 = no more reminders */
    bool seen;
    /* From here on it applies to the text with this fingerprint: if it changes, it starts over. */
    uint64_t print;
    bool read;               /* the Detail has been read to the end */
    bool closed;             /* answer accepted, or rejected for good: it can no longer be answered */
    bool mine;               /* an answer sent from here that may have reached the program */
    uint8_t question;        /* current question; after the last one there is the summary */
    uint8_t picks[KNOB_MAX_QUESTIONS];  /* chosen answers, one bit per option */
} ui_request_t;

typedef enum {
    UI_ITEM_OPTION,
    UI_ITEM_CONFIRM,  /* closes a multiple choice */
    UI_ITEM_SEND,     /* in the summary of several questions */
    UI_ITEM_RESTART,
} ui_item_kind_t;

/* A position in the turn of a request, besides rest. */
typedef struct {
    ui_item_kind_t kind;
    const knob_option_t *option;  /* only with UI_ITEM_OPTION */
    int index;                    /* which option */
} ui_item_t;

typedef enum {
    UI_OPEN,
    UI_UNREAD,         /* it opens by reading the whole Detail */
    UI_COMPUTER_ONLY,  /* the text is not complete: it can be approved only from the computer */
} ui_lock_t;

typedef struct {
    ui_info_t info;
    ui_settings_t settings;
    knob_state_t *state;   /* NULL until the bridge sends one */
    int64_t state_at;
    int64_t now;           /* milliseconds since startup */

    bool clock_known;
    int64_t clock_offset;  /* local Unix milliseconds - now */
    int64_t utc_offset;    /* milliseconds */

    ui_link_t link;
    int64_t link_down_since;
    int64_t link_retry_at;  /* 0 if not known */

    ui_screen_t screen;
    ui_view_t view;
    int selection;       /* segment chosen in the Dial, -1 if none */
    uint64_t request;    /* open request */
    int focus;           /* 0 = rest, then the options from 1 */
    int slide;           /* direction of the last detent, for the animation; 0 = none */
    bool holding;        /* long press in progress */
    uint64_t sending;    /* request whose outcome is awaited, 0 if none */
    uint64_t stopping;   /* thread that was asked to stop and whose outcome is awaited */
    bool retry;          /* the last answer was not sent: the option is still in focus */
    int64_t hint_until;  /* "Just tap once"; 0 if absent */
    uint64_t thread;     /* open thread */
    char resolved_text[96];
    bool resolved_elsewhere;  /* false if an answer sent from here may have resolved it */
    char sent_label[160];
    char sent_project[160];
    lv_color_t sent_color;
    int sent_angle;           /* where the ring closes from, in degrees */
    int64_t sent_at;
    ui_setting_t setting;
    int adjust;          /* value being adjusted */

    ui_dnd_t dnd;
    int64_t dnd_until;   /* 0 = until it is turned off */
    bool night;          /* it is time for Quiet hours */
    bool face_down;      /* face down: it stays silent, and taps and detents don't count */

    const char *toast_icon;
    lv_color_t toast_color;
    char toast_text[96];  /* at most TOAST_WIDTH wide */
    uint64_t toast_request;
    int64_t toast_until;  /* 0 if absent */

    ui_request_t requests[KNOB_MAX_WAITING];
    /* Threads marked as seen, as long as they stay in the same state. */
    struct {
        uint64_t id;
        knob_thread_status_t status;
    } dismissed[KNOB_MAX_THREADS];
} ui_model_t;

extern ui_model_t g_ui;

/* The status to show: a thread that is done and already seen, here or on the computer, stays open
 * but idle. */
knob_thread_status_t ui_thread_status(const knob_thread_t *thread);
/* The threads of the ring, as indices into state->threads: first those with something to say,
 * then the idle ones. */
int ui_listed_threads(int indices[KNOB_MAX_THREADS]);
/* How many have something to say: the idle ones don't count. */
int ui_active_count(void);
int ui_count_threads(knob_thread_status_t status);
const knob_waiting_t *ui_find_request(uint64_t id, int *index);
const knob_thread_t *ui_find_thread(const char *id);
bool ui_link_problem(void);

/* The open thread, NULL if it is gone. */
const knob_thread_t *ui_open_thread(void);
/* Whether its run can be stopped from here. */
bool ui_can_stop(const knob_thread_t *thread);

/* Whether this request can be answered from here. */
bool ui_can_answer(const knob_waiting_t *item);
/* The question on the screen; it equals question_count in the summary. */
int ui_question_index(const knob_waiting_t *item);
/* Whether the outcome of the answer to the request on the screen is awaited: nothing changes and no
 * gesture counts, except the side button. */
bool ui_awaiting_result(void);
/* The positions of the turn, from 1 to ui_item_count(). In read-only they are just the options. */
int ui_item_count(const knob_waiting_t *item);
ui_item_t ui_item_at(const knob_waiting_t *item, int position);
/* The answers chosen for a question, one bit per option. */
unsigned ui_picks(const knob_waiting_t *item, int question);
/* false for a "Confirm" that is missing some choices. */
bool ui_item_ready(const knob_waiting_t *item, const ui_item_t *target);
ui_lock_t ui_item_lock(const knob_waiting_t *item, const ui_item_t *target);
/* Whether it requires the long press instead of the tap. */
bool ui_needs_hold(const knob_waiting_t *item, const ui_item_t *target);
/* Whether reaching the end of the Detail unlocks any option. */
bool ui_reading_unlocks(const knob_waiting_t *item);
/* The Detail has reached the end; print is the fingerprint of the text it was showing. */
void ui_detail_read(uint64_t print);

/* The request in one line; if the agent gave no text, it says its type. */
const char *ui_request_summary(const knob_waiting_t *item);

/* Whether the alerts are silent, for whatever reason. */
bool ui_quiet(void);

int ui_setting_max(ui_setting_t setting);
int ui_setting_value(ui_setting_t setting);

/* ui_views.c */
void ui_views_create(lv_obj_t *screen);
void ui_views_render(void);
/* Scrolls the Detail; false if it is already at the end (or at the top). */
bool ui_views_scroll(int pixels);
bool ui_views_detail_at_top(void);
/* true if the last line is visible: from there a tap goes back to the request. */
bool ui_views_detail_at_end(void);
/* true if the text of the open request doesn't fit on the screen. */
bool ui_views_detail_needed(void);
/* true if the text to approve, or that of an option, is not fully visible. */
bool ui_views_text_cut(const knob_waiting_t *item);
bool ui_views_option_cut(const knob_waiting_t *item, const knob_option_t *option);
/* The name of an option, in the language in use if the agent doesn't write it. */
const char *ui_option_label(const knob_option_t *option);
lv_color_t ui_item_color(const knob_waiting_t *item, const ui_item_t *target);
