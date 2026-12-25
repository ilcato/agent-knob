#include "ui.h"

#include <stdio.h>
#include <string.h>
#include "alerts.h"
#include "ui_private.h"
#include "ui_ring.h"
#include "ui_text.h"
#include "ui_touch.h"

#define TICK_MS               80
#define BREATH_PERIOD_MS      2400
#define IDLE_MS               (20 * SECOND)
#define IDLE_REQUEST_MS       (30 * SECOND)
#define IDLE_DETAIL_MS        (60 * SECOND)
#define WAKE_REQUEST_MS       (20 * SECOND)
#define WAKE_MS               (10 * SECOND)
#define IN_USE_MS             (10 * SECOND)
#define SELECTION_MS          (6 * SECOND)
#define FOCUS_MS              (12 * SECOND)
#define TOAST_MS              (3 * SECOND)
#define RESOLVED_MS           1500
#define SENT_MS               700
#define RESULT_MS             (5 * SECOND)
/* The request has already disappeared: the outcome, if there is one, is on its way. */
#define RESULT_GONE_MS        SECOND
#define HOLD_MS               1200
#define HOLD_CUE_MS           400
#define SNOOZE_MS             (15 * MINUTE)
#define SEEN_REMINDER_MS      (10 * MINUTE)
#define EMPTY_OFF_MS          (10 * MINUTE)
#define LINK_LOST_CUE_MS      (30 * SECOND)
#define LINK_STABLE_MS        MINUTE
#define DETENT_TOUCH_BLOCK_MS 250
#define APPEAR_GUARD_MS       700
/* The time to draw a new text: a hand moving on the rotary ring takes longer. */
#define NEW_TEXT_MS           150
#define DETENT_CUE_GAP_MS     90
#define FAST_DETENT_MS        167
/* The alerts of the same state arrive together: it waits a moment to choose the most
 * important one, then for a second and a half only something more important plays. */
#define ALERT_GATHER_MS       150
#define ALERT_GROUP_MS        1500
#define DIM_PERCENT           10
/* The bridge corrects the clock every hour: a few seconds more or less at the edge of the time
 * range must not make it end and start again. */
#define NIGHT_SETTLE_MS       (10 * MINUTE)

ui_model_t g_ui;

static const ui_platform_t *s_platform;
static bool s_dirty;
static uint32_t s_last_tick;
static int64_t s_last_input = -HOUR;
static int64_t s_idle_at;
static int64_t s_choice_at;       /* last detent on a selection or a choice */
static int64_t s_outcome_until;
static int64_t s_last_detent = -HOUR;
static int64_t s_last_detent_cue = -HOUR;
static int64_t s_agents_seen_at;  /* last time with at least one active agent */
static int64_t s_link_up_since;
static bool s_link_lost_pending;
static int64_t s_minute = -1;
static int64_t s_second = -1;
static int64_t s_night_changed = -HOUR;

/* Changes every time what a tap would do changes. A contact counts only if it ends in the
 * same scene in which it began: it can't confirm something that appeared in the meantime. */
static uint32_t s_scene;
static uint32_t s_contact_scene;
static int s_hold_cues;

/* The answer whose outcome is awaited (g_ui.sending says to which request). */
static struct {
    uint32_t id;
    uint64_t answer;      /* fingerprint of what was answered */
    uint64_t print;       /* and of the request as it was at that moment */
    int focus;
    int64_t deadline;
    uint64_t thread;      /* the request's thread */
    bool gone;            /* the request is no longer in the latest state, but the thread is */
    char absent[KNOB_PROGRAM_BYTES];  /* the program that is not responding, if the outcome says so */
    knob_state_t *state;  /* arrived during the wait: it is applied after the outcome */
} s_send;
static uint32_t s_last_response;
/* An answer that expired without an outcome: it may still arrive. */
static struct {
    uint32_t id;
    uint64_t request;
    uint64_t answer;
} s_unsure;
/* Until when a detent doesn't choose: the text has just appeared and nobody can have read it. */
static int64_t s_guard_until;

static struct {
    bool set;
    knob_alert_t alert;
    uint64_t request;
    int64_t at;
} s_pending;
static int64_t s_last_alert_at = -HOUR;
static int s_last_alert_rank;

static void advance_clock(void)
{
    const uint32_t elapsed = lv_tick_elaps(s_last_tick);
    s_last_tick += elapsed;
    g_ui.now += elapsed;
}

/* ------------------------------------------------------------------ data */

knob_thread_status_t ui_thread_status(const knob_thread_t *thread)
{
    if (thread->status == KNOB_THREAD_DONE && !thread->unread) {
        return KNOB_THREAD_IDLE;
    }
    const uint64_t id = knob_id_hash(thread->id);
    for (int k = 0; k < KNOB_MAX_THREADS; ++k) {
        if (g_ui.dismissed[k].id == id) {
            return KNOB_THREAD_IDLE;
        }
    }
    return thread->status;
}

int ui_listed_threads(int indices[KNOB_MAX_THREADS])
{
    int count = 0;
    for (int idle = 0; idle <= 1 && g_ui.state != NULL; ++idle) {
        for (size_t i = 0; i < g_ui.state->thread_count; ++i) {
            if ((ui_thread_status(&g_ui.state->threads[i]) == KNOB_THREAD_IDLE) == idle) {
                indices[count++] = (int)i;
            }
        }
    }
    return count;
}

int ui_count_threads(knob_thread_status_t status)
{
    int count = 0;
    for (size_t i = 0; g_ui.state != NULL && i < g_ui.state->thread_count; ++i) {
        count += ui_thread_status(&g_ui.state->threads[i]) == status;
    }
    return count;
}

int ui_active_count(void)
{
    return g_ui.state != NULL ? (int)g_ui.state->thread_count - ui_count_threads(KNOB_THREAD_IDLE) : 0;
}

const knob_waiting_t *ui_find_request(uint64_t id, int *index)
{
    for (size_t i = 0; g_ui.state != NULL && i < g_ui.state->waiting_count; ++i) {
        if (knob_id_hash(g_ui.state->waiting[i].request_id) == id) {
            if (index != NULL) {
                *index = (int)i;
            }
            return &g_ui.state->waiting[i];
        }
    }
    return NULL;
}

const knob_thread_t *ui_find_thread(const char *id)
{
    for (size_t i = 0; g_ui.state != NULL && i < g_ui.state->thread_count; ++i) {
        if (strcmp(g_ui.state->threads[i].id, id) == 0) {
            return &g_ui.state->threads[i];
        }
    }
    return NULL;
}

bool ui_link_problem(void)
{
    if (g_ui.link == UI_LINK_OK) {
        return false;
    }
    return g_ui.state == NULL || g_ui.now - g_ui.link_down_since >= 5 * SECOND;
}

int ui_setting_max(ui_setting_t setting)
{
    switch (setting) {
    case SETTING_DND:
        return DND_COUNT - 1;
    case SETTING_ALWAYS_ON:
    case SETTING_NIGHT:
        return 1;
    case SETTING_NIGHT_FROM:
    case SETTING_NIGHT_TO:
        return HALF_HOURS - 1;
    default:
        return 5;
    }
}

int ui_setting_value(ui_setting_t setting)
{
    switch (setting) {
    case SETTING_DND:
        return g_ui.dnd;
    case SETTING_VOLUME:
        return g_ui.settings.volume;
    case SETTING_BRIGHTNESS:
        return g_ui.settings.brightness;
    case SETTING_ALWAYS_ON:
        return g_ui.settings.always_on;
    case SETTING_NIGHT:
        return g_ui.settings.night;
    case SETTING_NIGHT_FROM:
        return g_ui.settings.night_from;
    case SETTING_NIGHT_TO:
        return g_ui.settings.night_to;
    default:
        return 0;
    }
}

static ui_request_t *request_record(uint64_t id)
{
    for (int i = 0; i < KNOB_MAX_WAITING; ++i) {
        if (g_ui.requests[i].id == id) {
            return &g_ui.requests[i];
        }
    }
    return NULL;
}

/* ------------------------------------------------------------------ what can be confirmed */

/* Only if what is visible is current. */
static bool source_is_live(void)
{
    return g_ui.state->source == KNOB_SOURCE_ONLINE || g_ui.state->source == KNOB_SOURCE_DEMO;
}

static ui_request_t *record_of(const knob_waiting_t *item)
{
    return request_record(knob_id_hash(item->request_id));
}

/* The answer contains the labels: two equal ones couldn't be told apart. */
static bool can_answer_question(const knob_question_t *question)
{
    for (size_t i = 0; i < question->option_count; ++i) {
        if (question->options[i].label[0] == '\0') {
            return false;
        }
        for (size_t k = 0; k < i; ++k) {
            if (strcmp(question->options[i].label, question->options[k].label) == 0) {
                return false;
            }
        }
    }
    return question->option_count > 0 && question->id[0] != '\0';
}

bool ui_can_answer(const knob_waiting_t *item)
{
    const ui_request_t *record = record_of(item);
    if (!source_is_live() || item->read_only || item->revision[0] == '\0' || record == NULL || record->closed) {
        return false;
    }
    if (!item->is_question) {
        for (size_t i = 0; i < item->option_count; ++i) {
            if (item->options[i].decision[0] == '\0') {
                return false;
            }
        }
        return item->option_count > 0;
    }
    for (size_t i = 0; i < item->question_count; ++i) {
        if (!can_answer_question(&item->questions[i])) {
            return false;
        }
        for (size_t k = 0; k < i; ++k) {
            if (strcmp(item->questions[i].id, item->questions[k].id) == 0) {
                return false;
            }
        }
    }
    return item->question_count > 0;
}

int ui_question_index(const knob_waiting_t *item)
{
    return item->is_question && ui_can_answer(item) ? record_of(item)->question : 0;
}

static bool in_recap(const knob_waiting_t *item)
{
    return item->question_count > 1 && ui_question_index(item) == (int)item->question_count;
}

int ui_item_count(const knob_waiting_t *item)
{
    if (!item->is_question) {
        return (int)item->option_count;
    }
    if (item->question_count == 0) {
        return 0;
    }
    if (in_recap(item)) {
        return 2;
    }
    const knob_question_t *question = &item->questions[ui_question_index(item)];
    return (int)question->option_count + (question->multi_select && ui_can_answer(item) ? 1 : 0);
}

ui_item_t ui_item_at(const knob_waiting_t *item, int position)
{
    const int index = position - 1;
    if (in_recap(item)) {
        return (ui_item_t) { .kind = index == 0 ? UI_ITEM_SEND : UI_ITEM_RESTART };
    }
    if (!item->is_question) {
        return (ui_item_t) { .kind = UI_ITEM_OPTION, .option = &item->options[index], .index = index };
    }
    const knob_question_t *question = &item->questions[ui_question_index(item)];
    if (index >= (int)question->option_count) {
        return (ui_item_t) { .kind = UI_ITEM_CONFIRM };
    }
    return (ui_item_t) { .kind = UI_ITEM_OPTION, .option = &question->options[index], .index = index };
}

unsigned ui_picks(const knob_waiting_t *item, int question)
{
    return ui_can_answer(item) ? record_of(item)->picks[question] : 0;
}

bool ui_item_ready(const knob_waiting_t *item, const ui_item_t *target)
{
    if (target->kind != UI_ITEM_CONFIRM) {
        return true;
    }
    const int question = ui_question_index(item);
    return __builtin_popcount(ui_picks(item, question)) >= item->questions[question].min_selections;
}

const knob_thread_t *ui_open_thread(void)
{
    for (size_t i = 0; g_ui.state != NULL && i < g_ui.state->thread_count; ++i) {
        if (knob_id_hash(g_ui.state->threads[i].id) == g_ui.thread) {
            return &g_ui.state->threads[i];
        }
    }
    return NULL;
}

bool ui_can_stop(const knob_thread_t *thread)
{
    return thread != NULL && source_is_live() && thread->status == KNOB_THREAD_RUNNING && thread->stop_id != NULL &&
           thread->stop_id[0] != '\0';
}

/* An unknown decision counts as an approval: it is the most cautious case. */
static bool approves(const knob_option_t *option)
{
    return strcmp(option->decision, "decline") != 0 && strcmp(option->decision, "cancel") != 0;
}

ui_lock_t ui_item_lock(const knob_waiting_t *item, const ui_item_t *target)
{
    if (item->is_question || !approves(target->option)) {
        return UI_OPEN;
    }
    const bool no_text = item->summary[0] == '\0' && (item->detail == NULL || item->detail[0] == '\0');
    if (no_text || item->truncated) {  /* the bridge would reject the approval anyway */
        return UI_COMPUTER_ONLY;
    }
    if (!record_of(item)->read && (ui_views_text_cut(item) || ui_views_option_cut(item, target->option))) {
        return UI_UNREAD;
    }
    return UI_OPEN;
}

bool ui_needs_hold(const knob_waiting_t *item, const ui_item_t *target)
{
    if (!item->is_question) {
        return target->option->warning != NULL || strcmp(target->option->decision, "acceptAlways") == 0;
    }
    /* With an incomplete text only the gesture that sends the answer carries weight. */
    const bool multi = item->question_count > 0 && item->questions[0].multi_select;
    const bool sends = target->kind == UI_ITEM_SEND ||
                       (item->question_count == 1 && target->kind == (multi ? UI_ITEM_CONFIRM : UI_ITEM_OPTION));
    return item->truncated && sends;
}

bool ui_reading_unlocks(const knob_waiting_t *item)
{
    for (size_t i = 0; !item->is_question && ui_can_answer(item) && i < item->option_count; ++i) {
        const ui_item_t target = { .kind = UI_ITEM_OPTION, .option = &item->options[i], .index = (int)i };
        if (ui_item_lock(item, &target) == UI_UNREAD) {
            return true;
        }
    }
    return false;
}

void ui_detail_read(uint64_t print)
{
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    ui_request_t *record = item != NULL ? record_of(item) : NULL;
    /* The Detail doesn't redraw by itself: the text that was read may no longer be the current one. */
    if (record != NULL && record->print == print && !record->read) {
        const bool unlocks = ui_reading_unlocks(item);
        record->read = true;
        if (unlocks) {
            alerts_play(CUE_DOUBLE, 100);
        }
    }
}

/* ------------------------------------------------------------------ screen */

static void apply_brightness(void)
{
    const int percent = g_ui.screen == SCREEN_OFF   ? 0
                        : g_ui.screen == SCREEN_DIM ? DIM_PERCENT
                                                    : g_ui.settings.brightness * 20;
    s_platform->set_brightness(percent);
}

static void set_screen(ui_screen_t screen)
{
    if (g_ui.screen != screen) {
        g_ui.screen = screen;
        apply_brightness();
        s_dirty = true;
    }
}

/* What the screen is like when nobody is using it. */
static ui_screen_t resting_screen(void)
{
    return g_ui.settings.always_on && !g_ui.night && !g_ui.face_down ? SCREEN_DIM : SCREEN_OFF;
}

/* Keeps the screen on for at least ms from now. */
static void wake(int64_t ms)
{
    set_screen(SCREEN_ACTIVE);
    if (s_idle_at < g_ui.now + ms) {
        s_idle_at = g_ui.now + ms;
    }
}

static int64_t idle_time(void)
{
    return g_ui.view == VIEW_REQUEST ? IDLE_REQUEST_MS : g_ui.view == VIEW_DETAIL ? IDLE_DETAIL_MS : IDLE_MS;
}

static void cancel_hold(bool animated)
{
    if (g_ui.holding) {
        g_ui.holding = false;
        ui_ring_hold_end(animated);
        s_dirty = true;
    }
}

/* Moves the choice; 0 is rest, from which no tap can confirm. */
static void set_focus(int focus)
{
    cancel_hold(false);
    g_ui.focus = focus;
    g_ui.slide = 0;
    g_ui.retry = false;
    g_ui.hint_until = 0;
    ++s_scene;
    s_dirty = true;
}

/* Another text to decide on is about to appear on the screen. */
static void new_text(void)
{
    if (s_guard_until < g_ui.now + NEW_TEXT_MS) {
        s_guard_until = g_ui.now + NEW_TEXT_MS;
    }
}

static void show(ui_view_t view)
{
    new_text();
    set_focus(0);
    ui_ring_hold_end(false);
    g_ui.view = view;
    g_ui.selection = -1;
}

bool ui_awaiting_result(void)
{
    const ui_request_t *record = request_record(g_ui.sending);
    return g_ui.sending != 0 && g_ui.view == VIEW_REQUEST && g_ui.request == g_ui.sending && record != NULL &&
           record->print == s_send.print;
}

static void open_request(uint64_t id)
{
    show(VIEW_REQUEST);
    g_ui.request = id;
    if (ui_awaiting_result()) {
        g_ui.focus = s_send.focus;  /* only if it is still the request that was answered */
    }
}

static void set_toast(const char *icon, lv_color_t color, const char *text, uint64_t request)
{
    snprintf(g_ui.toast_text, sizeof(g_ui.toast_text), "%s", text);
    g_ui.toast_icon = icon;
    g_ui.toast_color = color;
    g_ui.toast_request = request;
    g_ui.toast_until = g_ui.now + TOAST_MS;
    s_dirty = true;
}

/* A screen change not caused by the user: taps already on their way don't count. */
static void guard_appearance(void)
{
    s_guard_until = g_ui.now + APPEAR_GUARD_MS;
    ui_touch_block(g_ui.now, APPEAR_GUARD_MS);
}

/* After every input: the request you have in front of you becomes "seen". */
static void note_input(void)
{
    s_last_input = g_ui.now;
    s_idle_at = g_ui.now + idle_time();
    if (g_ui.view == VIEW_REQUEST || g_ui.view == VIEW_DETAIL) {
        ui_request_t *record = request_record(g_ui.request);
        if (record != NULL && record->snoozed_until == 0) {
            record->seen = true;
            record->next_reminder = g_ui.now + SEEN_REMINDER_MS;
        }
    }
    s_dirty = true;
}

static void cue_detent(cue_t cue)
{
    if (cue == CUE_WALL || g_ui.now - s_last_detent_cue >= DETENT_CUE_GAP_MS) {
        s_last_detent_cue = g_ui.now;
        alerts_play(cue, 100);
    }
}

static void wall(void)
{
    alerts_play(CUE_WALL, 100);
}

/* ------------------------------------------------------------------ do not disturb, quiet hours */

bool ui_quiet(void)
{
    return g_ui.dnd != DND_OFF || g_ui.night || g_ui.face_down;
}

/* Milliseconds from now to the next seven in the morning; without a clock, eight hours. */
static int64_t until_morning(void)
{
    if (!g_ui.clock_known) {
        return 8 * HOUR;
    }
    const int64_t in_day = (g_ui.now + g_ui.clock_offset) % (24 * HOUR);
    const int64_t wait = 7 * HOUR - in_day;
    return wait > 0 ? wait : wait + 24 * HOUR;
}

static void set_dnd(ui_dnd_t dnd)
{
    g_ui.dnd = dnd;
    g_ui.dnd_until = dnd == DND_HOUR      ? g_ui.now + HOUR
                     : dnd == DND_MORNING ? g_ui.now + until_morning()
                                          : 0;
    s_dirty = true;
}

/* The silence is over: if someone is waiting, a single alert, for the oldest request. */
static void after_quiet(void)
{
    if (!ui_quiet() && g_ui.state != NULL && g_ui.state->waiting_count > 0) {
        const uint64_t oldest = knob_id_hash(g_ui.state->waiting[0].request_id);
        ui_request_t *record = request_record(oldest);
        if (record != NULL) {
            /* It becomes new again only for the reminders: what was read and answered stays. */
            record->arrived = g_ui.now;
            record->snoozed_until = 0;
            record->next_reminder = g_ui.now + 3 * MINUTE;
            record->seen = false;
        }
        ui_alert(KNOB_ALERT_APPROVAL, oldest);
    }
}

static void end_dnd(void)
{
    set_dnd(DND_OFF);
    after_quiet();
}

/* Whether it is now within the chosen range. Without a clock it isn't known, and alerts play. */
static bool night_hours(void)
{
    if (!g_ui.settings.night || !g_ui.clock_known) {
        return false;
    }
    const int half_hour = (int)((g_ui.now + g_ui.clock_offset) % (24 * HOUR) / (30 * MINUTE));
    const int from = g_ui.settings.night_from;
    const int to = g_ui.settings.night_to;
    return from <= to ? half_hour >= from && half_hour < to : half_hour >= from || half_hour < to;
}

static void check_night(void)
{
    const bool night = night_hours();
    if (night == g_ui.night || g_ui.now - s_night_changed < NIGHT_SETTLE_MS) {
        return;
    }
    s_night_changed = g_ui.now;
    g_ui.night = night;
    s_dirty = true;
    if (night && g_ui.screen == SCREEN_DIM) {
        set_screen(SCREEN_OFF);
    } else if (!night) {
        s_agents_seen_at = g_ui.now;
        if (g_ui.screen == SCREEN_OFF) {
            set_screen(resting_screen());
        }
        after_quiet();
    }
}

/* ------------------------------------------------------------------ alerts */

static int alert_rank(knob_alert_t alert)
{
    static const int RANKS[KNOB_ALERT_COUNT] = {
        [KNOB_ALERT_APPROVAL] = 4, [KNOB_ALERT_QUESTION] = 3, [KNOB_ALERT_ERROR] = 2, [KNOB_ALERT_DONE] = 1,
    };
    return RANKS[alert];
}

static cue_t alert_cue(knob_alert_t alert)
{
    static const cue_t CUES[KNOB_ALERT_COUNT] = {
        [KNOB_ALERT_APPROVAL] = CUE_APPROVAL,
        [KNOB_ALERT_QUESTION] = CUE_QUESTION,
        [KNOB_ALERT_DONE] = CUE_DONE,
        [KNOB_ALERT_ERROR] = CUE_ERROR,
    };
    return CUES[alert];
}

static void toast_for(uint64_t request)
{
    const knob_waiting_t *item = ui_find_request(request, NULL);
    if (item == NULL) {
        return;
    }
    const knob_thread_t *thread = ui_find_thread(item->thread_id);
    char text[sizeof(g_ui.toast_text)];
    snprintf(text, sizeof(text), "%s · %s", thread != NULL ? thread->project : "",
             item->is_question ? TR(toast_question) : TR(toast_approval));
    set_toast(UI_ICON_PLUS, item->is_question ? UI_VIOLET : UI_AMBER, text, request);
}

void ui_alert(knob_alert_t alert, uint64_t request)
{
    advance_clock();
    if (!s_pending.set || alert_rank(alert) > alert_rank(s_pending.alert)) {
        const int64_t at = s_pending.set ? s_pending.at : g_ui.now;
        s_pending.set = true;
        s_pending.alert = alert;
        s_pending.request = request;
        s_pending.at = at;
    }
}

static void deliver_alert(void)
{
    const knob_alert_t alert = s_pending.alert;
    const uint64_t request = s_pending.request;
    const int rank = alert_rank(alert);
    s_pending.set = false;
    if (ui_quiet()) {
        return;
    }
    const bool silent = g_ui.now - s_last_alert_at < ALERT_GROUP_MS && rank <= s_last_alert_rank;
    if (!silent) {
        s_last_alert_at = g_ui.now;
        s_last_alert_rank = rank;
    }
    const bool active = g_ui.screen == SCREEN_ACTIVE;
    const bool in_use = active && g_ui.now - s_last_input < IN_USE_MS;
    cue_t cue = alert_cue(alert);

    if (alert == KNOB_ALERT_DONE || alert == KNOB_ALERT_ERROR) {
        if (!in_use) {
            wake(WAKE_MS);
        }
    } else if (ui_find_request(request, NULL) == NULL) {
        return;
    } else if (active && (g_ui.view == VIEW_REQUEST || g_ui.view == VIEW_DETAIL)) {
        if (request == g_ui.request) {
            return;
        }
        cue = CUE_QUEUED;
        if (g_ui.view == VIEW_REQUEST) {
            toast_for(request);
        }
    } else if (active && (in_use || g_ui.view != VIEW_DIAL)) {
        if (g_ui.view == VIEW_DIAL) {
            cue = CUE_QUEUED;
        }
        toast_for(request);
    } else {
        open_request(request);
        guard_appearance();
        wake(WAKE_REQUEST_MS);
    }
    if (!silent) {
        alerts_play(cue, 100);
    }
    s_dirty = true;
}

/* The next reminder for a request never seen: 3, 8 and 18 minutes, then every 15 up to an hour. */
static int64_t next_reminder(const ui_request_t *record)
{
    static const int MINUTES[] = { 3, 8, 18, 33, 48 };
    for (size_t i = 0; !record->seen && i < sizeof(MINUTES) / sizeof(MINUTES[0]); ++i) {
        const int64_t at = record->arrived + MINUTES[i] * MINUTE;
        if (at > g_ui.now) {
            return at;
        }
    }
    return 0;
}

static void remind(void)
{
    bool reminded = false;
    for (size_t i = 0; g_ui.state != NULL && i < g_ui.state->waiting_count; ++i) {
        const knob_waiting_t *item = &g_ui.state->waiting[i];
        ui_request_t *record = request_record(knob_id_hash(item->request_id));
        if (record == NULL || record->next_reminder == 0 || g_ui.now < record->next_reminder) {
            continue;
        }
        if (record->snoozed_until != 0) {
            record->snoozed_until = 0;
            record->arrived = g_ui.now;
            record->seen = false;
        }
        record->next_reminder = next_reminder(record);
        /* One at a time: the other requests that are due move on to their next reminder. */
        if (reminded || ui_quiet() || ui_link_problem()) {
            continue;
        }
        reminded = true;
        alerts_play(item->is_question ? CUE_QUESTION : CUE_APPROVAL, 50);
        if (g_ui.screen != SCREEN_ACTIVE) {
            open_request(record->id);
            guard_appearance();
        }
        wake(WAKE_MS);
    }
}

/* ------------------------------------------------------------------ navigation */

/* The next request after index that is not postponed and doesn't already have an answer, starting
 * over if needed; -1 if there is none. */
static int next_open_request(int index)
{
    const int count = g_ui.state != NULL ? (int)g_ui.state->waiting_count : 0;
    for (int step = 1; step <= count; ++step) {
        const int candidate = (index + step) % count;
        const ui_request_t *record = request_record(knob_id_hash(g_ui.state->waiting[candidate].request_id));
        if (candidate != index && (record == NULL || (record->snoozed_until == 0 && !record->closed))) {
            return candidate;
        }
    }
    return -1;
}

static void open_request_at(int index)
{
    open_request(knob_id_hash(g_ui.state->waiting[index].request_id));
}

static void open_oldest(void)
{
    if (g_ui.state != NULL && g_ui.state->waiting_count > 0 && !ui_link_problem()) {
        const int index = next_open_request(-1);
        open_request_at(index >= 0 ? index : 0);
    } else {
        wall();
    }
}

static void turn_page(int direction)
{
    int index = 0;
    (void)ui_find_request(g_ui.request, &index);
    index += direction;
    if (index < 0) {
        show(VIEW_DIAL);
    } else if (index < (int)g_ui.state->waiting_count) {
        open_request_at(index);
    } else {
        wall();
    }
}

static void snooze_request(void)
{
    ui_request_t *record = request_record(g_ui.request);
    if (record != NULL) {
        record->snoozed_until = record->next_reminder = g_ui.now + SNOOZE_MS;
    }
    int index = 0;
    (void)ui_find_request(g_ui.request, &index);
    const int next = next_open_request(index);
    if (next >= 0) {
        open_request_at(next);
    } else {
        show(VIEW_DIAL);
    }
}

static void open_selected_thread(void)
{
    int indices[KNOB_MAX_THREADS];
    const int count = ui_listed_threads(indices);
    if (g_ui.selection >= count) {
        return;
    }
    const knob_thread_t *thread = &g_ui.state->threads[indices[g_ui.selection]];
    if (thread->status != KNOB_THREAD_WAITING) {
        g_ui.thread = knob_id_hash(thread->id);
        show(VIEW_THREAD);
        return;
    }
    for (size_t i = 0; i < g_ui.state->waiting_count; ++i) {
        if (strcmp(g_ui.state->waiting[i].thread_id, thread->id) == 0) {
            open_request_at((int)i);
            return;
        }
    }
    set_toast(UI_ICON_MONITOR, UI_AMBER, TR(use_computer), 0);
    wall();
}

static void dismiss_thread(void)
{
    for (size_t i = 0; g_ui.state != NULL && i < g_ui.state->thread_count; ++i) {
        const knob_thread_t *thread = &g_ui.state->threads[i];
        if (knob_id_hash(thread->id) != g_ui.thread) {
            continue;
        }
        for (int k = 0; k < KNOB_MAX_THREADS; ++k) {
            if (g_ui.dismissed[k].id == 0) {
                g_ui.dismissed[k].id = g_ui.thread;
                g_ui.dismissed[k].status = thread->status;
                break;
            }
        }
    }
    show(VIEW_DIAL);
}

/* ------------------------------------------------------------------ answers */

/* The text of "Already answered" must be taken before the old state disappears. */
static void remember_open_request(void)
{
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    if (item != NULL) {
        const knob_thread_t *thread = ui_find_thread(item->thread_id);
        const ui_request_t *record = record_of(item);
        const char *text = item->is_question && item->question_count > 0 ? item->questions[0].header
                                                                            : ui_request_summary(item);
        snprintf(g_ui.resolved_text, sizeof(g_ui.resolved_text), "%s · %.60s",
                 thread != NULL ? thread->project : "", text);
        g_ui.resolved_elsewhere = record == NULL || !record->mine;
    }
}

static void show_outcome(ui_view_t view)
{
    show(view);
    guard_appearance();
    g_ui.sent_at = g_ui.now;
    s_outcome_until = g_ui.now + (view == VIEW_SENT ? SENT_MS : RESOLVED_MS);
    alerts_play(view == VIEW_SENT ? CUE_SENT : CUE_DOUBLE, 100);
}

/* The answer had no effect. If the request is still on the screen as it was (on_page),
 * the option stays in focus and the same gesture tries again. */
static void not_sent(const char *text, uint64_t request, bool on_page)
{
    set_toast(UI_ICON_WARN, UI_RED, text, request);
    alerts_play(CUE_NOT_SENT, 100);
    if (on_page) {
        ++s_scene;
        guard_appearance();
        g_ui.retry = true;
        s_choice_at = g_ui.now;
    }
}

/* "Not sent: T3 is off": the bridge sent the name with the outcome. */
static const char *offline_text(void)
{
    static char s_text[96];
    if (s_send.absent[0] == '\0') {
        return TR(not_sent);
    }
    snprintf(s_text, sizeof(s_text), TR(not_sent_offline), s_send.absent);
    /* A long name would be cut: better the text without it. */
    return ui_text_width(&UI_MD22, s_text, 0) <= TOAST_WIDTH ? s_text : TR(not_sent);
}

/* The request is no longer the one being read: back to rest, to be read again. */
static void request_changed(void)
{
    show(VIEW_REQUEST);
    guard_appearance();
    set_toast(UI_ICON_WARN, UI_AMBER, TR(changed), 0);
}

static void restart_answers(ui_request_t *record)
{
    record->question = 0;
    memset(record->picks, 0, sizeof(record->picks));
}

/* Ends the wait for the outcome. KNOB_RESULT_NONE: it didn't arrive, nobody knows how it went. */
static void conclude(knob_result_t result)
{
    const uint64_t request = g_ui.sending;
    const bool on_page = ui_awaiting_result();
    ui_request_t *record = request_record(request);
    static ui_request_t s_unknown;  /* the request may have already disappeared */
    record = record != NULL ? record : &s_unknown;
    g_ui.sending = 0;
    s_dirty = true;
    switch (result) {
    case KNOB_RESULT_OK:
        record->closed = record->mine = true;
        if (on_page) {
            show_outcome(VIEW_SENT);
        } else {
            alerts_play(CUE_SENT, 100);
        }
        break;
    case KNOB_RESULT_RESOLVED:
        record->closed = true;
        if (on_page) {
            remember_open_request();
            show_outcome(VIEW_RESOLVED);
        } else {
            set_toast(UI_ICON_MONITOR, UI_GRAY, TR(resolved), 0);
            alerts_play(CUE_DOUBLE, 100);
        }
        break;
    case KNOB_RESULT_CHANGED:
        record->read = false;
        restart_answers(record);
        not_sent(TR(changed), request, on_page);
        if (on_page) {
            request_changed();
        }
        break;
    case KNOB_RESULT_READ_ONLY:
        record->closed = true;
        not_sent(TR(read_only), request, on_page);
        g_ui.retry = false;
        break;
    case KNOB_RESULT_NONE:
        record->mine = true;
        s_unsure.id = s_send.id;
        s_unsure.request = request;
        s_unsure.answer = s_send.answer;
        not_sent(TR(not_confirmed), request, on_page);
        break;
    default:
        not_sent(result == KNOB_RESULT_OFFLINE ? offline_text() : TR(not_sent), request, on_page);
        break;
    }
}

/* Ends the wait for the outcome of "Stop". */
static void conclude_stop(knob_result_t result)
{
    const bool on_page = g_ui.view == VIEW_THREAD && g_ui.thread == g_ui.stopping;
    g_ui.stopping = 0;
    s_dirty = true;
    if (result == KNOB_RESULT_OK && on_page) {
        show_outcome(VIEW_SENT);
    } else if (result == KNOB_RESULT_OK) {
        alerts_play(CUE_SENT, 100);
    } else if (result == KNOB_RESULT_RESOLVED) {
        set_toast(UI_ICON_CHECK, UI_GREEN, TR(already_done), 0);
        alerts_play(CUE_DOUBLE, 100);
    } else {
        not_sent(result == KNOB_RESULT_CHANGED     ? TR(work_changed)
                 : result == KNOB_RESULT_READ_ONLY ? TR(read_only)
                 : result == KNOB_RESULT_OFFLINE   ? offline_text()
                 : result == KNOB_RESULT_NONE      ? TR(not_confirmed)
                                                   : TR(not_sent), 0, false);
    }
    if (g_ui.view == VIEW_THREAD) {
        ++s_scene;
        guard_appearance();
    }
}

/* Applies the state that arrived while waiting for the outcome. */
static void apply_held_state(void)
{
    knob_state_t *state = s_send.state;
    s_send.state = NULL;
    if (state != NULL) {
        ui_set_state(state);
    }
}

/* An answer whose outcome was no longer awaited had been accepted. */
static void late_result(void)
{
    const uint64_t request = s_unsure.request;
    ui_request_t *record = request_record(request);
    s_unsure.id = 0;
    if (record != NULL) {
        record->closed = record->mine = true;
    }
    if (g_ui.sending == request) {
        /* A retry is in progress: the first one counts, which may differ from the current one. */
        conclude(s_unsure.answer == s_send.answer ? KNOB_RESULT_OK : KNOB_RESULT_RESOLVED);
        apply_held_state();
    } else if ((g_ui.view == VIEW_REQUEST || g_ui.view == VIEW_DETAIL) && g_ui.request == request) {
        remember_open_request();
        show_outcome(s_unsure.answer == s_send.answer ? VIEW_SENT : VIEW_RESOLVED);
    }
}

void ui_result(uint32_t response_id, knob_result_t result, const char *program)
{
    advance_clock();
    if (response_id == 0) {
        return;
    }
    snprintf(s_send.absent, sizeof(s_send.absent), "%s", program);
    if (g_ui.stopping != 0 && response_id == s_send.id) {
        conclude_stop(result);
    } else if (g_ui.sending != 0 && response_id == s_send.id) {
        conclude(result);
        apply_held_state();
    } else if (response_id == s_unsure.id && result == KNOB_RESULT_OK) {
        late_result();
    }
}

static void check_send(void)
{
    if (g_ui.stopping != 0 && g_ui.now >= s_send.deadline) {
        conclude_stop(KNOB_RESULT_NONE);
    }
    if (g_ui.sending != 0 && g_ui.now >= s_send.deadline) {
        ui_request_t *record = request_record(g_ui.sending);
        if (s_send.gone && record != NULL) {
            record->mine = true;
        }
        conclude(s_send.gone ? KNOB_RESULT_RESOLVED : KNOB_RESULT_NONE);
        apply_held_state();
    }
}

/* What the outcome will show: the chosen answers, or the name of the option. */
static void remember_sent(const knob_waiting_t *item, const ui_item_t *target)
{
    const knob_thread_t *thread = ui_find_thread(item->thread_id);
    snprintf(g_ui.sent_project, sizeof(g_ui.sent_project), "%s", thread != NULL ? thread->project : "");
    g_ui.sent_color = ui_item_color(item, target);
    g_ui.sent_angle = (int)(360.0f * ((float)g_ui.focus - 0.5f) / (float)ui_item_count(item));
    if (!item->is_question) {
        snprintf(g_ui.sent_label, sizeof(g_ui.sent_label), "%s", ui_option_label(target->option));
        return;
    }
    size_t length = 0;
    g_ui.sent_label[0] = '\0';
    for (size_t i = 0; i < item->question_count; ++i) {
        for (size_t k = 0; k < item->questions[i].option_count; ++k) {
            if ((ui_picks(item, (int)i) >> k & 1) != 0 && length < sizeof(g_ui.sent_label)) {
                length += (size_t)snprintf(g_ui.sent_label + length, sizeof(g_ui.sent_label) - length, "%s%s",
                                           length > 0 ? ", " : "", item->questions[i].options[k].label);
            }
        }
    }
}

/* Fingerprint of an answer: two attempts with the same choice have the same one. */
static uint64_t answer_print(const knob_response_t *response)
{
    uint64_t print = knob_id_hash(response->request_id);
    if (response->decision != NULL) {
        return print * 31 + knob_id_hash(response->decision);
    }
    for (size_t i = 0; i < response->answer_count; ++i) {
        print = print * 31 + knob_id_hash(response->answers[i].question_id);
        for (size_t k = 0; k < response->answers[i].label_count; ++k) {
            print = print * 31 + knob_id_hash(response->answers[i].labels[k]);
        }
    }
    return print;
}

/* The only place an answer is sent from. */
static void submit(const knob_waiting_t *item, const ui_item_t *target)
{
    if (g_ui.sending != 0 || g_ui.stopping != 0) {
        wall();
        return;
    }
    knob_response_t response = {
        .id = ++s_last_response,
        .request_id = item->request_id,
        .thread_id = item->thread_id,
        .revision = item->revision,
        .decision = item->is_question ? NULL : target->option->decision,
    };
    for (size_t i = 0; i < item->question_count; ++i) {
        const knob_question_t *question = &item->questions[i];
        response.answers[i].question_id = question->id;
        response.answers[i].multiple = question->multi_select;
        for (size_t k = 0; k < question->option_count; ++k) {
            if ((ui_picks(item, (int)i) >> k & 1) != 0) {
                response.answers[i].labels[response.answers[i].label_count++] = question->options[k].label;
            }
        }
        ++response.answer_count;
    }
    if (g_ui.link != UI_LINK_OK || !s_platform->respond(&response)) {
        not_sent(TR(not_sent), g_ui.request, true);
        return;
    }
    remember_sent(item, target);
    ++s_scene;
    g_ui.sending = g_ui.request;
    g_ui.retry = false;
    g_ui.toast_until = 0;
    s_send.id = response.id;
    s_send.answer = answer_print(&response);
    s_send.print = record_of(item)->print;
    s_send.focus = g_ui.focus;
    s_send.thread = knob_id_hash(item->thread_id);
    s_send.gone = false;
    s_send.deadline = g_ui.now + RESULT_MS;
    s_dirty = true;
}

/* The only place "Stop" is sent from. */
static void submit_stop(void)
{
    const knob_thread_t *thread = ui_open_thread();
    if (!ui_can_stop(thread) || g_ui.stopping != 0 || g_ui.sending != 0) {
        wall();
        return;
    }
    const knob_response_t command = { .id = ++s_last_response, .thread_id = thread->id, .stop_id = thread->stop_id };
    if (g_ui.link != UI_LINK_OK || !s_platform->respond(&command)) {
        not_sent(TR(not_sent), 0, false);
        guard_appearance();
        return;
    }
    snprintf(g_ui.sent_label, sizeof(g_ui.sent_label), "%s", TR(stop));
    snprintf(g_ui.sent_project, sizeof(g_ui.sent_project), "%s", thread->project);
    g_ui.sent_color = UI_AMBER;
    g_ui.sent_angle = 180;
    ++s_scene;
    g_ui.stopping = g_ui.thread;
    g_ui.toast_until = 0;
    s_send.id = command.id;
    s_send.gone = false;
    s_send.deadline = g_ui.now + RESULT_MS;
    s_dirty = true;
}

/* The current question has its answer: on to the next one, to the summary or to sending. */
static void answer_question(const knob_waiting_t *item, ui_request_t *record, const ui_item_t *target)
{
    if (item->question_count == 1) {
        submit(item, target);
        return;
    }
    ++record->question;
    set_focus(0);
    new_text();
    g_ui.slide = 1;
    ui_touch_block(g_ui.now, DETENT_TOUCH_BLOCK_MS);
    alerts_play(CUE_DETENT, 100);
}

/* The button in focus was tapped or, with held, held down all the way. */
static void press(const knob_waiting_t *item, bool held)
{
    const ui_item_t target = ui_item_at(item, g_ui.focus);
    if (!ui_can_answer(item)) {
        wall();
        return;
    }
    const ui_lock_t lock = ui_item_lock(item, &target);
    if (lock == UI_UNREAD) {
        show(VIEW_DETAIL);
        return;
    }
    if (lock != UI_OPEN || !ui_item_ready(item, &target) || ui_needs_hold(item, &target) != held) {
        wall();
        return;
    }
    ui_request_t *record = record_of(item);
    const int question = ui_question_index(item);
    switch (target.kind) {
    case UI_ITEM_OPTION:
        if (!item->is_question) {
            submit(item, &target);
        } else if (item->questions[question].multi_select) {
            record->picks[question] ^= (uint8_t)(1u << target.index);
            s_choice_at = g_ui.now;
            alerts_play(CUE_DETENT, 100);
        } else {
            record->picks[question] = (uint8_t)(1u << target.index);
            answer_question(item, record, &target);
        }
        break;
    case UI_ITEM_CONFIRM:
        answer_question(item, record, &target);
        break;
    case UI_ITEM_SEND:
        submit(item, &target);
        break;
    case UI_ITEM_RESTART:
        restart_answers(record);
        set_focus(0);
        new_text();
        ui_touch_block(g_ui.now, DETENT_TOUCH_BLOCK_MS);
        alerts_play(CUE_DETENT, 100);
        break;
    }
}

/* ------------------------------------------------------------------ settings */

static void apply_volume(int level)
{
    /* Half a decibel per unit: 5 is the maximum the board gives without distorting. */
    static const int PERCENT[] = { 0, 45, 60, 72, 86, 100 };
    s_platform->set_volume(PERCENT[level]);
}

/* Applies the value being adjusted at once; the real values change only on confirmation. */
static void preview_adjustment(void)
{
    if (g_ui.setting == SETTING_VOLUME) {
        apply_volume(g_ui.adjust);
        alerts_play(CUE_VOLUME_TEST, 100);
    } else if (g_ui.setting == SETTING_BRIGHTNESS) {
        s_platform->set_brightness(g_ui.adjust * 20);
    }
}

static void enter_setting(void)
{
    if (g_ui.setting == SETTING_INFO) {
        show(VIEW_INFO);
        return;
    }
    g_ui.adjust = ui_setting_value(g_ui.setting);
    show(VIEW_ADJUST);
}

static void close_adjustment(bool confirm)
{
    if (confirm) {
        switch (g_ui.setting) {
        case SETTING_DND:
            set_dnd((ui_dnd_t)g_ui.adjust);
            break;
        case SETTING_VOLUME:
            g_ui.settings.volume = (uint8_t)g_ui.adjust;
            break;
        case SETTING_BRIGHTNESS:
            g_ui.settings.brightness = (uint8_t)g_ui.adjust;
            break;
        case SETTING_ALWAYS_ON:
            g_ui.settings.always_on = g_ui.adjust != 0;
            break;
        case SETTING_NIGHT:
            g_ui.settings.night = g_ui.adjust != 0;
            s_night_changed = -HOUR;  /* whoever changes it wants it right away */
            break;
        case SETTING_NIGHT_FROM:
            g_ui.settings.night_from = (uint8_t)g_ui.adjust;
            s_night_changed = -HOUR;
            break;
        case SETTING_NIGHT_TO:
            g_ui.settings.night_to = (uint8_t)g_ui.adjust;
            s_night_changed = -HOUR;
            break;
        default:
            break;
        }
        s_platform->save_settings(&g_ui.settings);
    }
    apply_volume(g_ui.settings.volume);
    apply_brightness();
    show(VIEW_SETTINGS);
}

/* ------------------------------------------------------------------ inputs */

static void turn_choice(int direction)
{
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    const int count = item != NULL ? ui_item_count(item) : 0;
    if (count == 0) {
        wall();
        return;
    }
    if (ui_can_answer(item) && g_ui.now < s_guard_until) {
        return;
    }
    set_focus((g_ui.focus + direction + count + 1) % (count + 1));
    if (g_ui.toast_until != 0 && g_ui.toast_request == 0) {
        g_ui.toast_until = 0;  /* "Changed" covers the line that says what is being decided */
    }
    g_ui.slide = direction;
    s_choice_at = g_ui.now;
    /* Also applies to a tap on the detent lines: a second tap right after doesn't confirm. */
    ui_touch_block(g_ui.now, DETENT_TOUCH_BLOCK_MS);
    bool heavy = false;
    if (g_ui.focus > 0) {
        const ui_item_t target = ui_item_at(item, g_ui.focus);
        heavy = (target.option != NULL && target.option->warning != NULL) ||
                (ui_can_answer(item) && ui_needs_hold(item, &target));
    }
    cue_detent(heavy ? CUE_DOUBLE : CUE_DETENT);
}

static void turn_dial(int direction)
{
    int indices[KNOB_MAX_THREADS];
    const int count = ui_link_problem() ? 0 : ui_listed_threads(indices);
    if (count == 0) {
        wall();
        return;
    }
    g_ui.selection = g_ui.selection < 0 ? (direction > 0 ? 0 : count - 1)
                                        : (g_ui.selection + direction + count) % count;
    s_choice_at = g_ui.now;
    cue_detent(CUE_DETENT);
}

static void turn_adjustment(int direction)
{
    int value = g_ui.adjust + direction;
    if (g_ui.setting == SETTING_NIGHT_FROM || g_ui.setting == SETTING_NIGHT_TO) {
        value = (value + HALF_HOURS) % HALF_HOURS;  /* after 23:30 comes midnight */
    }
    const int minimum = g_ui.setting == SETTING_BRIGHTNESS ? 1 : 0;
    if (value < minimum || value > ui_setting_max(g_ui.setting)) {
        wall();
        return;
    }
    g_ui.adjust = value;
    preview_adjustment();
    cue_detent(CUE_DETENT);
}

void ui_knob(int direction)
{
    advance_clock();
    if (ui_awaiting_result() || g_ui.face_down) {
        return;
    }
    wake(0);
    ui_touch_block(g_ui.now, DETENT_TOUCH_BLOCK_MS);
    const bool fast = g_ui.now - s_last_detent < FAST_DETENT_MS;
    s_last_detent = g_ui.now;
    switch (g_ui.view) {
    case VIEW_DIAL:
        turn_dial(direction);
        break;
    case VIEW_REQUEST:
        turn_choice(direction);
        break;
    case VIEW_DETAIL:
        if (ui_views_scroll(direction * (fast ? 120 : 60))) {
            cue_detent(CUE_DETENT);
        } else {
            wall();
        }
        break;
    case VIEW_SETTINGS:
        g_ui.setting = (ui_setting_t)((g_ui.setting + direction + SETTING_COUNT) % SETTING_COUNT);
        g_ui.slide = direction;
        cue_detent(CUE_DETENT);
        break;
    case VIEW_ADJUST:
        turn_adjustment(direction);
        break;
    default:
        wall();
        break;
    }
    note_input();
}

void ui_button(bool long_press)
{
    advance_clock();
    wake(0);
    if (long_press) {
        if (g_ui.dnd == DND_OFF) {
            set_dnd(DND_ON);
            alerts_play(CUE_DOUBLE, 100);
        } else {
            end_dnd();
        }
    } else if (g_ui.view == VIEW_DIAL) {
        g_ui.setting = SETTING_VOLUME;
        show(VIEW_SETTINGS);
    } else if (g_ui.view == VIEW_ADJUST) {
        close_adjustment(false);
    } else if (g_ui.view == VIEW_DETAIL) {
        show(VIEW_REQUEST);
    } else {
        show(VIEW_DIAL);
        apply_held_state();
    }
    note_input();
}

static void turn_face_down(void)
{
    if (g_ui.view == VIEW_ADJUST) {
        close_adjustment(false);
    }
    show(VIEW_DIAL);
    apply_held_state();
    g_ui.toast_until = 0;
    g_ui.face_down = true;
    ui_touch_block(g_ui.now, 0);
    set_screen(SCREEN_OFF);
}

void ui_motion(motion_event_t event)
{
    advance_clock();
    if (event == MOTION_FACE_DOWN) {
        turn_face_down();
    } else if (event == MOTION_FACE_UP) {
        g_ui.face_down = false;
        guard_appearance();
        wake(WAKE_MS);
        after_quiet();
    } else if (event == MOTION_BUMP && g_ui.screen != SCREEN_ACTIVE && !g_ui.face_down && !g_ui.night) {
        /* Not at night: a footstep near the bedside table would be enough. */
        guard_appearance();
        wake(WAKE_MS);
    }
    s_dirty = true;
}

static bool inside(int x, int y, int center_y, int width, int height)
{
    return LV_ABS(x - UI_CENTER) <= width / 2 && LV_ABS(y - center_y) <= height / 2;
}

static bool on_button(int x, int y)
{
    return inside(x, y, UI_CENTER, 360, 140);
}

static void tap_request(int x, int y)
{
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    if (item == NULL) {
        return;
    }
    if (inside(x, y, 143, 330, 40)) {
        turn_choice(-1);
    } else if (inside(x, y, 325, 336, 36)) {
        turn_choice(1);
    } else if (on_button(x, y)) {
        if (g_ui.focus == 0) {
            show(VIEW_DETAIL);
        } else {
            press(item, false);
        }
    } else if (g_ui.focus == 0 && !in_recap(item) && inside(x, y, 373, 180, 56)) {
        /* With the text cut the button is "Read all", otherwise "Later". */
        if (ui_views_detail_needed()) {
            show(VIEW_DETAIL);
        } else {
            snooze_request();
        }
    }
}

/* "Stop", in the thread screen. */
static bool on_stop_button(int x, int y)
{
    return g_ui.view == VIEW_THREAD && inside(x, y, 373, 180, 56) && g_ui.stopping == 0 && ui_can_stop(ui_open_thread());
}

/* The other screens don't draw the toast, or have something else to tap there. */
static bool on_toast(int x, int y)
{
    const bool drawn = g_ui.view == VIEW_DIAL || g_ui.view == VIEW_THREAD || g_ui.view == VIEW_SETTINGS;
    return drawn && g_ui.toast_until != 0 && inside(x, y, 86, 236, 52);
}

/* "Seen", in the thread screen: only for a thread that has finished or is in error. */
static bool on_seen_button(int x, int y)
{
    const knob_thread_t *thread = ui_open_thread();
    if (thread == NULL || !inside(x, y, 373, 180, 56)) {
        return false;
    }
    const knob_thread_status_t status = ui_thread_status(thread);
    return status == KNOB_THREAD_DONE || status == KNOB_THREAD_ERROR;
}

static void tap(int x, int y)
{
    if (on_toast(x, y) && g_ui.toast_request != 0 && ui_find_request(g_ui.toast_request, NULL) != NULL) {
        const uint64_t request = g_ui.toast_request;
        g_ui.toast_until = 0;
        open_request(request);
        return;
    }
    switch (g_ui.view) {
    case VIEW_DIAL:
        if (g_ui.selection >= 0) {
            open_selected_thread();
        } else if (g_ui.state != NULL && g_ui.state->waiting_count > 0) {
            open_oldest();
        }
        break;
    case VIEW_REQUEST:
        tap_request(x, y);
        break;
    case VIEW_DETAIL:
        /* Only at the end, where the screen says so. A second tap would land on "Later" or reopen the
         * Detail. */
        if (ui_views_detail_at_end()) {
            show(VIEW_REQUEST);
            guard_appearance();
        }
        break;
    case VIEW_THREAD:
        if (on_stop_button(x, y) || g_ui.stopping == g_ui.thread) {
            wall();  /* it requires the long press, or is waiting for the outcome */
        } else if (on_seen_button(x, y)) {
            dismiss_thread();
        }
        break;
    case VIEW_SETTINGS:
        if (inside(x, y, 143, 330, 40)) {
            ui_knob(-1);
        } else if (inside(x, y, 325, 336, 36)) {
            ui_knob(1);
        } else if (inside(x, y, UI_CENTER, 360, 140)) {
            enter_setting();
        }
        break;
    case VIEW_ADJUST:
        close_adjustment(true);
        break;
    case VIEW_INFO:
        show(VIEW_SETTINGS);
        break;
    default:
        break;
    }
}

/* The button in focus, if a confirmation now would have an effect. */
static const knob_waiting_t *confirmable(ui_item_t *target)
{
    const knob_waiting_t *item = g_ui.view == VIEW_REQUEST ? ui_find_request(g_ui.request, NULL) : NULL;
    if (item == NULL || g_ui.focus == 0 || !ui_can_answer(item)) {
        return NULL;
    }
    *target = ui_item_at(item, g_ui.focus);
    return ui_item_ready(item, target) && ui_item_lock(item, target) == UI_OPEN ? item : NULL;
}

static void begin_contact(int x, int y)
{
    if (on_stop_button(x, y) && s_contact_scene == s_scene && ui_touch_held(g_ui.now) >= 0) {
        g_ui.holding = true;
        s_hold_cues = 0;
        return;
    }
    ui_item_t target;
    s_choice_at = g_ui.now;
    const knob_waiting_t *item = on_button(x, y) ? confirmable(&target) : NULL;
    if (item != NULL && s_contact_scene == s_scene && ui_needs_hold(item, &target) && ui_touch_held(g_ui.now) >= 0) {
        g_ui.holding = true;
        s_hold_cues = 0;
    }
}

/* A finger still for too long on a button that wants a tap doesn't confirm: the screen says so. */
static void long_contact(int x, int y)
{
    ui_item_t target;
    const knob_waiting_t *item = on_button(x, y) ? confirmable(&target) : NULL;
    if (item != NULL && !ui_needs_hold(item, &target)) {
        g_ui.hint_until = g_ui.now + TOAST_MS;
        wall();
    }
}

/* Swiping right: the previous question or, from the first one, the previous page. */
static void previous_page(void)
{
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    if (item != NULL && ui_question_index(item) > 0) {
        --record_of(item)->question;
        set_focus(0);
        new_text();
    } else {
        turn_page(-1);
    }
}

static void swipe(ui_touch_event_t direction)
{
    switch (g_ui.view) {
    case VIEW_DIAL:
        if (direction == UI_TOUCH_SWIPE_LEFT) {
            open_oldest();
        } else if (direction == UI_TOUCH_SWIPE_UP) {
            g_ui.setting = SETTING_VOLUME;
            show(VIEW_SETTINGS);
        }
        break;
    case VIEW_REQUEST:
        if (direction == UI_TOUCH_SWIPE_LEFT) {
            turn_page(1);
        } else if (direction == UI_TOUCH_SWIPE_RIGHT) {
            previous_page();
        } else if (direction == UI_TOUCH_SWIPE_UP) {
            show(VIEW_DETAIL);
        }
        break;
    case VIEW_DETAIL:
        if (direction == UI_TOUCH_SWIPE_RIGHT || (direction == UI_TOUCH_SWIPE_DOWN && ui_views_detail_at_top())) {
            show(VIEW_REQUEST);
        }
        break;
    case VIEW_THREAD:
        if (direction == UI_TOUCH_SWIPE_RIGHT || direction == UI_TOUCH_SWIPE_DOWN) {
            show(VIEW_DIAL);
        }
        break;
    case VIEW_SETTINGS:
        if (direction == UI_TOUCH_SWIPE_RIGHT || direction == UI_TOUCH_SWIPE_DOWN) {
            show(VIEW_DIAL);
        }
        break;
    case VIEW_ADJUST:
        if (direction == UI_TOUCH_SWIPE_RIGHT || direction == UI_TOUCH_SWIPE_DOWN) {
            close_adjustment(false);
        }
        break;
    case VIEW_INFO:
        if (direction == UI_TOUCH_SWIPE_RIGHT || direction == UI_TOUCH_SWIPE_DOWN) {
            show(VIEW_SETTINGS);
        }
        break;
    default:
        break;
    }
}

/* Touch arrives while LVGL is reading its inputs: changing screen there would delete objects
 * it is using, so the action happens right after. */
static struct {
    ui_touch_result_t touch;
    uint32_t scene;
} s_touches[4];
static int s_first_touch;
static int s_touch_count;

static void handle_touch(void *unused)
{
    (void)unused;
    const ui_touch_result_t touch = s_touches[s_first_touch].touch;
    const uint32_t scene = s_touches[s_first_touch].scene;
    s_first_touch = (s_first_touch + 1) % 4;
    --s_touch_count;
    if (g_ui.screen != SCREEN_ACTIVE) {
        wake(IDLE_MS);
    } else if (ui_awaiting_result()) {
        return;
    } else if (touch.type == UI_TOUCH_DOWN) {
        begin_contact(touch.x, touch.y);
    } else if (scene != s_scene) {
        /* The screen changed under the finger: the gesture was meant for something else. */
    } else if (touch.type == UI_TOUCH_TAP) {
        tap(touch.x, touch.y);
    } else if (touch.type == UI_TOUCH_LONG) {
        long_contact(touch.x, touch.y);
    } else if (touch.type == UI_TOUCH_HELD && g_ui.view == VIEW_THREAD) {
        submit_stop();
    } else if (touch.type == UI_TOUCH_HELD) {
        ui_item_t target;
        const knob_waiting_t *item = confirmable(&target);
        if (item != NULL) {
            press(item, true);
        }
    } else {
        swipe(touch.type);
    }
    note_input();
}

static void post_touch(ui_touch_result_t touch)
{
    if (s_touch_count == 4) {
        return;  /* better to lose a gesture than to carry it out late */
    }
    const int slot = (s_first_touch + s_touch_count) % 4;
    s_touches[slot].touch = touch;
    s_touches[slot].scene = s_contact_scene;
    ++s_touch_count;
    if (lv_async_call(handle_touch, NULL) != LV_RESULT_OK) {
        --s_touch_count;
    }
}

/* The progress of the long press. It completes only on a touch sample, which proves that the
 * finger is still there: never because time has passed. */
static void follow_hold(bool sampled)
{
    if (!g_ui.holding) {
        return;
    }
    const int held = ui_touch_held(g_ui.now);
    if (held < 0 || s_contact_scene != s_scene) {
        cancel_hold(true);
        return;
    }
    if (!sampled) {
        return;
    }
    ui_ring_hold((float)held / HOLD_MS, UI_AMBER, UI_HOLD_TRACK);
    if (s_hold_cues < 2 && held >= HOLD_CUE_MS * (s_hold_cues + 1)) {
        ++s_hold_cues;
        alerts_play(CUE_HOLD, 100);
    }
    if (held >= HOLD_MS) {
        cancel_hold(false);
        ui_touch_block(g_ui.now, 0);  /* the rest of the contact doesn't count */
        alerts_play(CUE_HOLD_DONE, 100);
        post_touch((ui_touch_result_t) { .type = UI_TOUCH_HELD });
    }
}

void ui_touch_lost(void)
{
    advance_clock();
    ui_touch_block(g_ui.now, 0);
}

bool ui_touch(int points, int x, int y)
{
    advance_clock();
    const ui_touch_result_t result = ui_touch_sample(points, x, y, g_ui.now);
    if (g_ui.face_down) {
        ui_touch_block(g_ui.now, 0);
        return false;
    }
    if (result.type == UI_TOUCH_DOWN) {
        s_contact_scene = s_scene;
        if (g_ui.screen != SCREEN_ACTIVE) {
            /* The first tap only turns the screen on: the contact is consumed until release. */
            ui_touch_block(g_ui.now, 0);
        }
    }
    if (result.type != UI_TOUCH_NONE) {
        post_touch(result);
    }
    follow_hold(points > 0);
    return ui_touch_is_active() && g_ui.view == VIEW_DETAIL;
}

/* ------------------------------------------------------------------ from the bridge */

void ui_set_info(const ui_info_t *info)
{
    g_ui.info = *info;
    s_dirty = true;
}

void ui_set_link(ui_link_t link, uint32_t retry_ms)
{
    advance_clock();
    g_ui.link_retry_at = retry_ms > 0 ? g_ui.now + retry_ms : 0;
    if (g_ui.link == UI_LINK_OK && link != UI_LINK_OK) {
        g_ui.link_down_since = g_ui.now;
        s_link_lost_pending = g_ui.now - s_link_up_since >= LINK_STABLE_MS;
    } else if (g_ui.link != UI_LINK_OK && link == UI_LINK_OK) {
        s_link_up_since = g_ui.now;
        s_link_lost_pending = false;
    }
    g_ui.link = link;
    s_dirty = true;
    if (link != UI_LINK_OK && g_ui.stopping != 0) {
        conclude_stop(KNOB_RESULT_NONE);
    }
    if (link != UI_LINK_OK && g_ui.sending != 0) {
        /* The outcome arrives only on the answer's connection, and that one is gone. */
        conclude(KNOB_RESULT_NONE);
        apply_held_state();
    }
}

void ui_set_clock(int64_t unix_seconds, int utc_offset_min)
{
    advance_clock();
    g_ui.utc_offset = utc_offset_min * MINUTE;
    g_ui.clock_offset = unix_seconds * SECOND + g_ui.utc_offset - g_ui.now;
    g_ui.clock_known = true;
    s_dirty = true;
}

/* Aligns the local memories (reminders, "seen") with the current requests and threads. */
static void sync_records(void)
{
    const knob_state_t *state = g_ui.state;
    for (int i = 0; i < KNOB_MAX_WAITING; ++i) {
        if (g_ui.requests[i].id != 0 && ui_find_request(g_ui.requests[i].id, NULL) == NULL) {
            g_ui.requests[i].id = 0;
        }
    }
    for (size_t i = 0; i < state->waiting_count; ++i) {
        const uint64_t id = knob_id_hash(state->waiting[i].request_id);
        const uint64_t print = knob_waiting_print(&state->waiting[i]);
        ui_request_t *record = request_record(id);
        if (record == NULL && (record = request_record(0)) != NULL) {
            *record = (ui_request_t) {
                .id = id, .arrived = g_ui.now, .next_reminder = g_ui.now + 3 * MINUTE, .print = print
            };
        } else if (record != NULL && record->print != print) {
            record->print = print;
            record->read = record->closed = false;
            restart_answers(record);
        }
    }
    for (int k = 0; k < KNOB_MAX_THREADS; ++k) {
        bool same = false;
        for (size_t i = 0; i < state->thread_count && !same; ++i) {
            same = knob_id_hash(state->threads[i].id) == g_ui.dismissed[k].id &&
                   state->threads[i].status == g_ui.dismissed[k].status;
        }
        if (!same) {
            g_ui.dismissed[k].id = 0;
        }
    }
}

static bool has_request(const knob_state_t *state, uint64_t id)
{
    for (size_t i = 0; i < state->waiting_count; ++i) {
        if (knob_id_hash(state->waiting[i].request_id) == id) {
            return true;
        }
    }
    return false;
}

/* An answered request leaves its thread behind. If they disappear together there was no answer: the
 * bridge restarted, the program closed or the user disconnected it. */
static bool has_thread(const knob_state_t *state, uint64_t id)
{
    for (size_t i = 0; i < state->thread_count; ++i) {
        if (knob_id_hash(state->threads[i].id) == id) {
            return true;
        }
    }
    return false;
}

/* Fingerprint of what the open thread's button would do. */
static uint64_t work_print(void)
{
    const knob_thread_t *thread = g_ui.view == VIEW_THREAD ? ui_open_thread() : NULL;
    return thread == NULL ? 0 : knob_id_hash(ui_can_stop(thread) ? thread->stop_id : "") * 8 + ui_thread_status(thread);
}

void ui_set_state(knob_state_t *state)
{
    advance_clock();
    if (g_ui.sending != 0) {
        s_send.gone = !has_request(state, g_ui.sending) && has_thread(state, s_send.thread);
        if (s_send.gone && s_send.deadline > g_ui.now + RESULT_GONE_MS) {
            s_send.deadline = g_ui.now + RESULT_GONE_MS;
        }
        if (ui_awaiting_result()) {
            knob_state_free(s_send.state);
            s_send.state = state;
            return;
        }
    }
    const bool request_open = g_ui.view == VIEW_REQUEST || g_ui.view == VIEW_DETAIL;
    const knob_waiting_t *open_item = request_open ? ui_find_request(g_ui.request, NULL) : NULL;
    const bool was_answerable = open_item != NULL && ui_can_answer(open_item);
    const uint64_t shown_print = open_item != NULL ? knob_waiting_print(open_item) : 0;
    const uint64_t shown_thread = open_item != NULL ? knob_id_hash(open_item->thread_id) : 0;
    if (request_open) {
        remember_open_request();
    }
    const uint64_t shown_work = work_print();
    /* The selection follows the thread, not the position in the ring. */
    int indices[KNOB_MAX_THREADS];
    int count = ui_listed_threads(indices);
    const uint64_t selected =
        g_ui.selection >= 0 && g_ui.selection < count ? knob_id_hash(g_ui.state->threads[indices[g_ui.selection]].id) : 0;

    knob_state_free(g_ui.state);
    g_ui.state = state;
    g_ui.state_at = g_ui.now;
    sync_records();

    count = ui_listed_threads(indices);
    g_ui.selection = -1;
    for (int i = 0; i < count && selected != 0; ++i) {
        if (knob_id_hash(state->threads[indices[i]].id) == selected) {
            g_ui.selection = i;
        }
    }
    open_item = request_open ? ui_find_request(g_ui.request, NULL) : NULL;
    if (request_open && open_item == NULL && !has_thread(state, shown_thread)) {
        show(VIEW_DIAL);
        guard_appearance();
    } else if (request_open && open_item == NULL) {
        show_outcome(VIEW_RESOLVED);
    } else if (open_item != NULL && (was_answerable || ui_can_answer(open_item))) {
        /* In read-only there is nothing to protect: the page just updates. */
        if (knob_waiting_print(open_item) != shown_print) {
            request_changed();
        } else if (!was_answerable && g_ui.view == VIEW_REQUEST) {
            set_focus(0);
            guard_appearance();
        }
    } else if (g_ui.view == VIEW_THREAD) {
        if (ui_open_thread() == NULL) {
            show(VIEW_DIAL);
        } else if (work_print() != shown_work) {
            /* The button at the bottom changed: whoever was about to press it wanted the previous one. */
            cancel_hold(false);
            ++s_scene;
            guard_appearance();
        }
    }
    if (ui_active_count() > 0) {
        s_agents_seen_at = g_ui.now;
    }
    if (g_ui.screen == SCREEN_OFF) {
        set_screen(resting_screen());
    }
    g_ui.slide = 0;
    s_dirty = true;
}

/* ------------------------------------------------------------------ time */

static void check_timeouts(void)
{
    if (g_ui.toast_until != 0 && g_ui.now >= g_ui.toast_until) {
        g_ui.toast_until = 0;
        s_dirty = true;
    }
    if (g_ui.view == VIEW_DIAL && g_ui.selection >= 0 && g_ui.now - s_choice_at >= SELECTION_MS) {
        g_ui.selection = -1;
        s_dirty = true;
    }
    if (g_ui.hint_until != 0 && g_ui.now >= g_ui.hint_until) {
        g_ui.hint_until = 0;
        s_dirty = true;
    }
    if (g_ui.view == VIEW_REQUEST && g_ui.focus > 0 && !ui_awaiting_result() && g_ui.now - s_choice_at >= FOCUS_MS) {
        set_focus(0);
    }
    if ((g_ui.view == VIEW_RESOLVED || g_ui.view == VIEW_SENT) && g_ui.now >= s_outcome_until) {
        const int next = next_open_request(-1);
        if (next >= 0) {
            open_request_at(next);
        } else {
            show(VIEW_DIAL);
        }
        guard_appearance();
        wake(WAKE_MS);
    }
    if (g_ui.dnd != DND_OFF && g_ui.dnd_until != 0 && g_ui.now >= g_ui.dnd_until) {
        end_dnd();
    }
    if (g_ui.screen == SCREEN_ACTIVE && g_ui.now >= s_idle_at && !ui_awaiting_result()) {
        if (g_ui.view == VIEW_ADJUST) {
            close_adjustment(false);
        }
        show(VIEW_DIAL);
        set_screen(resting_screen());
    }
    if (g_ui.screen == SCREEN_DIM && g_ui.link == UI_LINK_OK) {
        if (ui_active_count() > 0) {
            s_agents_seen_at = g_ui.now;
        } else if (g_ui.now - s_agents_seen_at >= EMPTY_OFF_MS) {
            set_screen(SCREEN_OFF);
        }
    }
}

static void check_link(void)
{
    if (g_ui.link == UI_LINK_OK) {
        return;
    }
    const int64_t down = g_ui.now - g_ui.link_down_since;
    const bool on_request = g_ui.view == VIEW_REQUEST || g_ui.view == VIEW_DETAIL || g_ui.view == VIEW_THREAD;
    if (ui_link_problem() && on_request) {
        show(VIEW_DIAL);
    }
    if (s_link_lost_pending && down >= LINK_LOST_CUE_MS) {
        s_link_lost_pending = false;
        if (!ui_quiet()) {
            alerts_play(CUE_BRIDGE_LOST, 100);
        }
    }
}

static void tick_cb(lv_timer_t *timer)
{
    (void)timer;
    advance_clock();
    check_link();
    check_send();
    follow_hold(false);
    check_night();
    check_timeouts();
    /* No alerts or reminders during a long press or a submission: they arrive right after. */
    const bool busy = g_ui.holding || ui_awaiting_result();
    if (s_pending.set && !busy && g_ui.now - s_pending.at >= ALERT_GATHER_MS) {
        deliver_alert();
    }
    /* Every second the screens with a countdown, every minute those with the time. */
    const int64_t second = g_ui.now / SECOND;
    if (second != s_second) {
        s_second = second;
        if (!busy) {
            remind();
        }
        s_dirty |= g_ui.link != UI_LINK_OK && g_ui.view == VIEW_DIAL;
    }
    const int64_t minute = (g_ui.now + g_ui.clock_offset) / MINUTE;
    if (minute != s_minute) {
        s_minute = minute;
        s_dirty |= g_ui.view != VIEW_DETAIL;
    }
    if (s_dirty) {
        s_dirty = false;
        ui_views_render();
        g_ui.slide = 0;
    }
    if (g_ui.screen == SCREEN_ACTIVE) {
        ui_ring_breathe((float)(g_ui.now % BREATH_PERIOD_MS) / BREATH_PERIOD_MS);
    }
}

void ui_create(lv_display_t *display, const ui_platform_t *platform, const ui_settings_t *settings)
{
    s_platform = platform;
    s_last_tick = lv_tick_get();
    g_ui.settings = *settings;
    g_ui.selection = -1;
    g_ui.link = UI_LINK_WIFI;
    g_ui.setting = SETTING_VOLUME;
    s_idle_at = 2 * MINUTE;
    apply_brightness();
    apply_volume(g_ui.settings.volume);
    ui_views_create(lv_display_get_screen_active(display));
    lv_timer_create(tick_cb, TICK_MS, NULL);
    s_dirty = true;
}
