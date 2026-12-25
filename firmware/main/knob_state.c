#include "knob_state.h"

#include <stdio.h>
#include <string.h>
#include "cJSON.h"
#include "esp_heap_caps.h"

/* The state and its strings are in a single block: the strings follow the structure. */
typedef struct {
    char *next;
    char *end;
} arena_t;

static const char *copy(arena_t *arena, const cJSON *object, const char *name, const char *fallback)
{
    const char *value = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(object, name));
    if (value == NULL) {
        return fallback;
    }
    size_t size = strlen(value) + 1;
    if (size > (size_t)(arena->end - arena->next)) {
        return fallback;
    }
    char *out = memcpy(arena->next, value, size);
    arena->next += size;
    return out;
}

static bool flag(const cJSON *object, const char *name)
{
    return cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(object, name));
}

static int lookup(const cJSON *object, const char *name, const char *const *values, int count, int fallback)
{
    const char *value = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(object, name));
    for (int i = 0; value != NULL && i < count; ++i) {
        if (strcmp(value, values[i]) == 0) {
            return i;
        }
    }
    return fallback;
}

static int min_selections(const cJSON *question)
{
    const cJSON *minimum = cJSON_GetObjectItemCaseSensitive(question, "minSelections");
    return cJSON_IsNumber(minimum) && minimum->valueint >= 0 ? minimum->valueint : 1;
}

static int duration_s(const cJSON *thread)
{
    const cJSON *duration = cJSON_GetObjectItemCaseSensitive(thread, "durationMs");
    return cJSON_IsNumber(duration) && duration->valuedouble >= 0 ? (int)(duration->valuedouble / 1000) : -1;
}

static size_t read_options(arena_t *arena, const cJSON *parent, knob_option_t *options)
{
    size_t count = 0;
    const cJSON *item;
    cJSON_ArrayForEach(item, cJSON_GetObjectItemCaseSensitive(parent, "options")) {
        if (count == KNOB_MAX_OPTIONS) {
            break;
        }
        options[count++] = (knob_option_t) {
            .label = copy(arena, item, "label", ""),
            .decision = copy(arena, item, "decision", ""),
            .warning = copy(arena, item, "warning", NULL),
            .description = copy(arena, item, "description", NULL),
        };
    }
    return count;
}

static void read_waiting(arena_t *arena, const cJSON *item, knob_waiting_t *waiting)
{
    waiting->is_question = lookup(item, "type", (const char *const[]) { "question" }, 1, -1) == 0;
    waiting->read_only = flag(item, "readOnly");
    waiting->truncated = flag(item, "truncated");
    waiting->request_id = copy(arena, item, "requestId", "");
    waiting->thread_id = copy(arena, item, "threadId", "");
    waiting->created_at = copy(arena, item, "createdAt", "");
    waiting->revision = copy(arena, item, "revision", "");
    waiting->kind = copy(arena, item, "kind", "");
    waiting->summary = copy(arena, item, "summary", "");
    waiting->detail = copy(arena, item, "detail", NULL);
    waiting->reason = copy(arena, item, "reason", NULL);
    waiting->option_count = read_options(arena, item, waiting->options);

    const cJSON *source;
    cJSON_ArrayForEach(source, cJSON_GetObjectItemCaseSensitive(item, "questions")) {
        if (waiting->question_count == KNOB_MAX_QUESTIONS) {
            break;
        }
        knob_question_t *question = &waiting->questions[waiting->question_count++];
        question->id = copy(arena, source, "id", "");
        question->header = copy(arena, source, "header", "");
        question->question = copy(arena, source, "question", "");
        question->multi_select = flag(source, "multiSelect");
        question->min_selections = min_selections(source);
        question->option_count = read_options(arena, source, question->options);
    }
}

knob_state_t *knob_state_from_json(const cJSON *message, size_t json_len)
{
    static const char *const SOURCES[] = { "online", "offline", "unpaired", "demo" };
    static const char *const STATUSES[] = { "idle", "running", "waiting", "done", "error" };

    const cJSON *threads = cJSON_GetObjectItemCaseSensitive(message, "threads");
    const cJSON *waiting = cJSON_GetObjectItemCaseSensitive(message, "waiting");
    if (!cJSON_IsArray(threads) || !cJSON_IsArray(waiting)) {
        return NULL;
    }
    size_t size = sizeof(knob_state_t) + json_len + 1;
    knob_state_t *state = heap_caps_calloc(1, size, MALLOC_CAP_SPIRAM);
    if (state == NULL) {
        return NULL;
    }
    arena_t arena = {
        .next = (char *)(state + 1),
        .end = (char *)state + size,
    };
    state->source = (knob_source_t)lookup(message, "source", SOURCES, 4, KNOB_SOURCE_OFFLINE);
    state->source_name = copy(&arena, message, "sourceName", NULL);

    const cJSON *item;
    cJSON_ArrayForEach(item, threads) {
        if (state->thread_count == KNOB_MAX_THREADS) {
            break;
        }
        state->threads[state->thread_count++] = (knob_thread_t) {
            .id = copy(&arena, item, "id", ""),
            .project = copy(&arena, item, "project", ""),
            .title = copy(&arena, item, "title", ""),
            .provider = copy(&arena, item, "provider", ""),
            .origin = copy(&arena, item, "origin", NULL),
            .status = (knob_thread_status_t)lookup(item, "status", STATUSES, 5, KNOB_THREAD_IDLE),
            .unread = flag(item, "unread"),
            .since = copy(&arena, item, "since", NULL),
            .status_detail = copy(&arena, item, "statusDetail", NULL),
            .last_message = copy(&arena, item, "lastMessage", NULL),
            .stop_id = copy(&arena, item, "stopId", NULL),
            .duration_s = duration_s(item),
        };
    }
    cJSON_ArrayForEach(item, waiting) {
        if (state->waiting_count == KNOB_MAX_WAITING) {
            break;
        }
        read_waiting(&arena, item, &state->waiting[state->waiting_count++]);
    }
    return state;
}

void knob_state_free(knob_state_t *state)
{
    heap_caps_free(state);
}

#define FNV_START 0xcbf29ce484222325ULL
#define FNV_PRIME 0x100000001b3ULL

/* FNV-1a. The final byte separates one text from the next and a missing one from an empty one. */
static uint64_t add_text(uint64_t hash, const char *text)
{
    for (const char *at = text; at != NULL && *at != '\0'; ++at) {
        hash = (hash ^ (uint8_t)*at) * FNV_PRIME;
    }
    return (hash ^ (text != NULL ? 0xFF : 0xFE)) * FNV_PRIME;
}

static uint64_t add_number(uint64_t hash, uint64_t number)
{
    return (hash ^ number) * FNV_PRIME;
}

uint64_t knob_id_hash(const char *id)
{
    uint64_t hash = FNV_START;
    for (; *id != '\0'; ++id) {
        hash = (hash ^ (uint8_t)*id) * FNV_PRIME;
    }
    return hash != 0 ? hash : 1;
}

static uint64_t add_options(uint64_t hash, const knob_option_t *options, size_t count)
{
    hash = add_number(hash, count);
    for (size_t i = 0; i < count; ++i) {
        hash = add_text(hash, options[i].label);
        hash = add_text(hash, options[i].decision);
        hash = add_text(hash, options[i].warning);
        hash = add_text(hash, options[i].description);
    }
    return hash;
}

uint64_t knob_waiting_print(const knob_waiting_t *waiting)
{
    uint64_t hash = add_number(FNV_START, (waiting->is_question ? 2 : 0) + (waiting->truncated ? 1 : 0));
    hash = add_text(hash, waiting->revision);
    hash = add_text(hash, waiting->thread_id);
    hash = add_text(hash, waiting->kind);
    hash = add_text(hash, waiting->summary);
    hash = add_text(hash, waiting->detail);
    hash = add_text(hash, waiting->reason);
    hash = add_options(hash, waiting->options, waiting->option_count);
    hash = add_number(hash, waiting->question_count);
    for (size_t i = 0; i < waiting->question_count; ++i) {
        const knob_question_t *question = &waiting->questions[i];
        hash = add_text(hash, question->id);
        hash = add_text(hash, question->header);
        hash = add_text(hash, question->question);
        hash = add_number(hash, question->multi_select ? 1 + (uint64_t)question->min_selections : 0);
        hash = add_options(hash, question->options, question->option_count);
    }
    return hash;
}

knob_result_t knob_result_from_json(const cJSON *message, uint32_t *response_id, char program[KNOB_PROGRAM_BYTES])
{
    static const char *const CODES[] = { "resolved", "changed", "read_only", "offline", "error" };
    const char *origin = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(message, "origin"));
    snprintf(program, KNOB_PROGRAM_BYTES, "%s", origin != NULL ? origin : "");
    const cJSON *id = cJSON_GetObjectItemCaseSensitive(message, "responseId");
    *response_id = cJSON_IsNumber(id) && id->valuedouble >= 1 && id->valuedouble <= UINT32_MAX
                       ? (uint32_t)id->valuedouble : 0;
    if (flag(message, "ok")) {
        return KNOB_RESULT_OK;
    }
    return (knob_result_t)(KNOB_RESULT_RESOLVED + lookup(message, "code", CODES, 5, 4));
}

bool knob_alert_from_string(const char *kind, knob_alert_t *alert)
{
    static const char *const KINDS[KNOB_ALERT_COUNT] = { "approval", "question", "done", "error" };
    for (int i = 0; kind != NULL && i < KNOB_ALERT_COUNT; ++i) {
        if (strcmp(kind, KINDS[i]) == 0) {
            *alert = (knob_alert_t)i;
            return true;
        }
    }
    return false;
}
