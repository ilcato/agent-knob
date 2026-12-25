/*
 * The state received from the bridge ("state" message in docs/protocol.md) in C structures.
 * The limits are those guaranteed by the bridge (see docs/protocol.md).
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define KNOB_MAX_THREADS   24
#define KNOB_MAX_WAITING   16
#define KNOB_MAX_OPTIONS   8
#define KNOB_MAX_QUESTIONS 4

typedef enum {
    KNOB_SOURCE_ONLINE,    /* current state */
    KNOB_SOURCE_OFFLINE,   /* a program is not responding: last known state */
    KNOB_SOURCE_UNPAIRED,  /* a program must be connected again, or there is none */
    KNOB_SOURCE_DEMO,      /* fake data */
} knob_source_t;

typedef enum {
    KNOB_THREAD_IDLE,
    KNOB_THREAD_RUNNING,
    KNOB_THREAD_WAITING,
    KNOB_THREAD_DONE,
    KNOB_THREAD_ERROR,
} knob_thread_status_t;

typedef enum {
    KNOB_ALERT_APPROVAL,
    KNOB_ALERT_QUESTION,
    KNOB_ALERT_DONE,
    KNOB_ALERT_ERROR,
    KNOB_ALERT_COUNT,
} knob_alert_t;

/* The outcome of an answer: the "code" field of a "result" message. */
typedef enum {
    KNOB_RESULT_OK,
    KNOB_RESULT_RESOLVED,   /* already answered elsewhere */
    KNOB_RESULT_CHANGED,    /* it is no longer the request that was on the screen */
    KNOB_RESULT_READ_ONLY,  /* the bridge can't answer */
    KNOB_RESULT_OFFLINE,    /* the agent's program is not responding */
    KNOB_RESULT_ERROR,
    KNOB_RESULT_NONE,       /* no outcome: nobody knows how it went */
} knob_result_t;

typedef struct {
    const char *id;
    const char *project;
    const char *title;
    const char *provider;
    const char *origin;         /* the program it comes from; NULL if there is no need to say it */
    knob_thread_status_t status;
    bool unread;
    const char *since;          /* ISO date; NULL if missing, like the following fields */
    const char *status_detail;
    const char *last_message;
    const char *stop_id;        /* the run in progress, if it can be stopped from the knob */
    int duration_s;             /* -1 if missing */
} knob_thread_t;

typedef struct {
    const char *label;
    const char *decision;     /* approvals only */
    const char *warning;      /* approvals only; NULL if missing */
    const char *description;  /* questions only; NULL if missing */
} knob_option_t;

typedef struct {
    const char *id;
    const char *header;
    const char *question;
    bool multi_select;
    int min_selections;       /* with multi_select: how many answers are needed at least */
    size_t option_count;
    knob_option_t options[KNOB_MAX_OPTIONS];
} knob_question_t;

typedef struct {
    bool is_question;
    bool read_only;   /* it can't be answered from the knob */
    bool truncated;   /* a text has been truncated: it doesn't show everything being approved */
    const char *request_id;
    const char *thread_id;
    const char *created_at;   /* ISO date; empty if not known */
    const char *revision;     /* goes back with the answer; empty if it can't be answered */
    /* Approval */
    const char *kind;
    const char *summary;
    const char *detail;       /* NULL if missing */
    const char *reason;       /* NULL if missing */
    size_t option_count;
    knob_option_t options[KNOB_MAX_OPTIONS];
    /* Question */
    size_t question_count;
    knob_question_t questions[KNOB_MAX_QUESTIONS];
} knob_waiting_t;

typedef struct {
    knob_source_t source;
    const char *source_name;    /* the program not responding or to be connected; NULL if not known */
    size_t thread_count;
    knob_thread_t threads[KNOB_MAX_THREADS];
    size_t waiting_count;
    knob_waiting_t waiting[KNOB_MAX_WAITING];
} knob_state_t;

struct cJSON;

/* Converts a "state" message already read by cJSON. json_len is the length of the original
 * text: it is enough to hold all the strings. The text strings are never NULL,
 * except where noted. Returns NULL if out of memory or if the message is not valid. */
knob_state_t *knob_state_from_json(const struct cJSON *message, size_t json_len);

/* Frees the state and all its strings. */
void knob_state_free(knob_state_t *state);

/* Fingerprint of an identifier: the screens remember this instead of the string,
 * which belongs to the state and disappears with it. It is never 0. */
uint64_t knob_id_hash(const char *id);

/* Fingerprint of what a request shows: if it changes, what has been read no longer counts. */
uint64_t knob_waiting_print(const knob_waiting_t *waiting);

/* Space for the short name of a program, "origin" in the protocol. */
#define KNOB_PROGRAM_BYTES 24

/* The outcome of a "result" message; *response_id is the answer it refers to, 0 if missing. In
 * program, with KNOB_RESULT_OFFLINE, the program that is not responding; empty if the bridge
 * doesn't say it. */
knob_result_t knob_result_from_json(const struct cJSON *message, uint32_t *response_id,
                                    char program[KNOB_PROGRAM_BYTES]);

/* Recognizes the "kind" field of an "alert" message. */
bool knob_alert_from_string(const char *kind, knob_alert_t *alert);
