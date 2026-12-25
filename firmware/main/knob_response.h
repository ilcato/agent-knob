/*
 * An answer or a command from the user, to be sent to the bridge: the "respond", "answer" and
 * "stop" messages of docs/protocol.md. It doesn't depend on the board: the simulator checks its
 * content.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "knob_state.h"

typedef struct {
    uint32_t id;  /* different for every confirmation, never 0 */
    const char *request_id;
    const char *thread_id;
    const char *revision;
    const char *stop_id;   /* if present, it is the command to stop that run: only id and thread_id count */
    const char *decision;  /* NULL if it is the answer to questions */
    size_t answer_count;
    struct {
        const char *question_id;
        bool multiple;  /* the choices are a list, even if there is only one */
        size_t label_count;
        const char *labels[KNOB_MAX_OPTIONS];
    } answers[KNOB_MAX_QUESTIONS];
} knob_response_t;

/* The JSON message, to be freed with cJSON_free(). NULL if out of memory. */
char *knob_response_to_json(const knob_response_t *response);
