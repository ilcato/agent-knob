#include "knob_response.h"

#include "cJSON.h"

static bool add_answer(cJSON *answers, const knob_response_t *response, size_t index)
{
    const char *id = response->answers[index].question_id;
    const char *const *labels = response->answers[index].labels;
    const size_t count = response->answers[index].label_count;
    if (!response->answers[index].multiple) {
        return count == 1 && cJSON_AddStringToObject(answers, id, labels[0]) != NULL;
    }
    cJSON *list = cJSON_AddArrayToObject(answers, id);
    for (size_t i = 0; i < count && list != NULL; ++i) {
        if (!cJSON_AddItemToArray(list, cJSON_CreateString(labels[i]))) {
            return false;
        }
    }
    return list != NULL;
}

static char *stop_to_json(const knob_response_t *response)
{
    cJSON *root = cJSON_CreateObject();
    const bool complete = cJSON_AddStringToObject(root, "type", "stop") != NULL &&
                          cJSON_AddNumberToObject(root, "responseId", response->id) != NULL &&
                          cJSON_AddStringToObject(root, "threadId", response->thread_id) != NULL &&
                          cJSON_AddStringToObject(root, "stopId", response->stop_id) != NULL;
    char *text = complete ? cJSON_PrintUnformatted(root) : NULL;
    cJSON_Delete(root);
    return text;
}

char *knob_response_to_json(const knob_response_t *response)
{
    if (response->stop_id != NULL) {
        return stop_to_json(response);
    }
    cJSON *root = cJSON_CreateObject();
    /* A message with a piece missing must not be sent. */
    bool complete =
        cJSON_AddStringToObject(root, "type", response->decision != NULL ? "respond" : "answer") != NULL &&
        cJSON_AddNumberToObject(root, "responseId", response->id) != NULL &&
        cJSON_AddStringToObject(root, "requestId", response->request_id) != NULL &&
        cJSON_AddStringToObject(root, "threadId", response->thread_id) != NULL &&
        cJSON_AddStringToObject(root, "revision", response->revision) != NULL;
    if (response->decision != NULL) {
        complete = complete && cJSON_AddStringToObject(root, "decision", response->decision) != NULL;
    } else {
        cJSON *answers = cJSON_AddObjectToObject(root, "answers");
        complete = complete && answers != NULL && response->answer_count > 0;
        for (size_t i = 0; complete && i < response->answer_count; ++i) {
            complete = add_answer(answers, response, i);
        }
    }
    char *text = complete ? cJSON_PrintUnformatted(root) : NULL;
    cJSON_Delete(root);
    return text;
}
