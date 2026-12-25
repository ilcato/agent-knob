/*
 * The texts of the interface, one set per language.
 *
 * To add a language: a ui_strings_xx.c file with its table, an entry in
 * ui_language_t and in ui_strings.c. The simulator checks that no text is missing and that the
 * placeholders (%d, %s) are the same as in English, in the same order. An alphabet other than
 * the Western Latin one also requires regenerating the fonts with tools/fonts.
 *
 * The agents' texts (commands, questions, titles) come from the bridge and are not translated. What
 * the bridge can't say, like the name of a standard option, is said by this table.
 */
#pragma once

typedef enum { UI_LANGUAGE_EN, UI_LANGUAGE_COUNT } ui_language_t;

/* Texts only: ui_strings_check() walks through the structure as a list. */
typedef struct {
    /* Dates and durations. The days start from Thursday, like January 1, 1970. */
    const char *weekdays[7];
    const char *months[12];
    const char *date;             /* day of the week, day, month */
    const char *just_now;
    const char *minutes_ago;
    const char *hours_ago;
    const char *days_ago;
    const char *lasted_minutes;
    const char *lasted_seconds;
    /* Status of a thread, in uppercase */
    const char *status_idle;
    const char *status_running;
    const char *status_waiting;
    const char *status_done;
    const char *status_error;
    /* Counts: "1 error", "3 errors" */
    const char *count_waiting[2];
    const char *count_error[2];
    const char *count_running[2];
    const char *count_done[2];
    const char *count_idle[2];
    /* Dial */
    const char *waits_caption[2];
    const char *waits[2];
    const char *no_agents;
    const char *demo;
    const char *dnd_caption;
    const char *night_caption;
    const char *dnd_until;         /* also for Quiet hours */
    const char *dnd_until_off;
    const char *tap_to_open;
    const char *tap_for_details;
    const char *position;
    /* Type of request, in uppercase and as a sentence when the agent says nothing else */
    const char *kind_command;
    const char *kind_file_change;
    const char *kind_file_read;
    const char *kind_permission;
    const char *kind_mcp;
    const char *kind_other;
    const char *kind_question;
    const char *ask_command;
    const char *ask_file_change;
    const char *ask_file_read;
    const char *ask_permission;
    const char *ask_mcp;
    const char *ask_other;
    const char *ask_unknown;       /* not even known whether it is an approval */
    const char *ask_question;
    /* Standard options of an approval */
    const char *accept;
    const char *accept_for_session;
    const char *accept_always;
    const char *decline;
    const char *cancel;
    /* Request */
    const char *request;
    const char *read_all;
    const char *later;
    const char *read_only;
    const char *answer_on_computer;
    const char *use_computer;       /* the same, short enough for a toast */
    const char *answer_in;  /* the program in which to answer */
    const char *resolved;
    const char *resolved_where;
    /* Answer */
    const char *confirm;           /* closes a multiple choice */
    const char *send_answers;
    const char *restart;
    const char *recap;             /* in uppercase */
    const char *turn_to_send;
    const char *tap_to_send;
    const char *tap_to_check;      /* how many are already chosen */
    const char *choose_at_least;
    const char *hold_to_confirm;
    const char *keep_holding;
    const char *one_tap;
    const char *tap_to_retry;
    const char *tap_to_read;
    const char *read_to_unlock;
    const char *incomplete_text;
    const char *approve_on_computer;
    const char *end_unlocks;
    const char *all_read;
    const char *sending;
    const char *sent_caption;
    const char *not_sent;
    const char *not_sent_offline;  /* the program that is not responding */
    const char *not_confirmed;     /* the outcome didn't arrive: it may have been sent */
    const char *changed;
    const char *toast_approval;
    const char *toast_question;
    /* Detail and thread */
    const char *options_caption;
    const char *line_position;
    const char *text_continues;
    const char *seen;
    const char *stop;              /* stops the working agent */
    const char *hold;              /* below "Stop": it requires the long press */
    const char *stopping;
    const char *already_done;      /* it has finished, or someone is already stopping it */
    const char *work_changed;      /* another one has begun, or the agent is asking you something */
    /* Settings */
    const char *settings_caption;
    const char *settings[8];
    const char *adjust_captions[7];
    const char *dnd_values[4];
    const char *off_on[2];
    const char *level;
    const char *tap_to_adjust;
    const char *turn_to_adjust;
    const char *tap_to_confirm;
    const char *info_caption;
    const char *info_address;
    const char *info_bridge;
    const char *not_connected;
    const char *tap_to_go_back;
    /* Startup and connection */
    const char *joining_wifi;
    const char *joining_bridge;
    const char *firmware;
    const char *last_update;
    const char *last_update_with;  /* followed by the number of pending requests */
    const char *still_waiting;
    const char *retry;
    const char *setup_title;
    const char *setup_detail;
    const char *failed_title;
    const char *failed_detail;
    const char *wifi_title;
    const char *wifi_detail;
    const char *key_title;
    const char *key_detail;
    const char *version_title;
    const char *version_detail;
    const char *bridge_title;
    const char *bridge_detail;
    const char *unpaired_title;    /* the program to connect again */
    const char *unpaired_title_unnamed;
    const char *unpaired_detail;
    const char *source_caption;
    const char *source_title;      /* the program that is not responding */
    const char *source_title_unnamed;
    const char *source_detail;
    const char *source_detail_unnamed;
} ui_strings_t;

extern const ui_strings_t UI_STRINGS_EN;

/* The table in use: English, until ui_strings_select() chooses another one. */
extern const ui_strings_t *g_strings;
#define TR(field) (g_strings->field)

/* Chooses the table; applies from the next drawing. With English alone nobody calls it. */
void ui_strings_select(ui_language_t language);

/* How many texts are missing or have placeholders different from English. For the simulator. */
int ui_strings_check(ui_language_t language);
