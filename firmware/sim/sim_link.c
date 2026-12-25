/*
 * The interface driven by another program, which connects it to a real bridge (e2e/).
 *
 * Reads one command per line and answers each with one line: what is on the screen, in JSON.
 * Time passes only with the commands.
 *
 *   message <json>      a message from the bridge, as it arrives on the WebSocket
 *   link <0|1>          the connection drops, or comes back
 *   knob <-1|1>         one detent
 *   button              the side button
 *   down|stay <x> <y> <ms>, up    a finger
 *   drag <x> <y> <x> <y>          a swipe
 *   run <ms>            lets time pass
 */
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "cJSON.h"
#include "sim.h"
#include "ui_private.h"

/* Like handle_message() in bridge_client.c and handle_net() in main.c, without the board in between. */
static void receive(const char *json)
{
    cJSON *root = cJSON_Parse(json);
    const char *type = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(root, "type"));
    if (type == NULL) {
        fail("message from the bridge", "not recognized");
    } else if (strcmp(type, "state") == 0) {
        state(json);
    } else if (strcmp(type, "alert") == 0) {
        knob_alert_t alert;
        const char *id = cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(root, "requestId"));
        if (knob_alert_from_string(cJSON_GetStringValue(cJSON_GetObjectItemCaseSensitive(root, "kind")), &alert)) {
            ui_alert(alert, id != NULL ? knob_id_hash(id) : 0);
        }
    } else if (strcmp(type, "result") == 0) {
        uint32_t response_id;
        char program[KNOB_PROGRAM_BYTES];
        const knob_result_t result = knob_result_from_json(root, &response_id, program);
        ui_result(response_id, result, program);
    } else if (strcmp(type, "hello") == 0) {
        const cJSON *time = cJSON_GetObjectItemCaseSensitive(root, "time");
        const cJSON *offset = cJSON_GetObjectItemCaseSensitive(root, "utcOffsetMin");
        if (cJSON_IsNumber(time) && cJSON_IsNumber(offset)) {
            ui_set_clock((int64_t)time->valuedouble, offset->valueint);
        }
    }
    cJSON_Delete(root);
}

static void add_request(cJSON *screen)
{
    static const char *const LOCKS[] = { "open", "unread", "computer" };
    static const char *const KINDS[] = { "option", "confirm", "send", "restart" };
    const knob_waiting_t *item =
        g_ui.view == VIEW_REQUEST || g_ui.view == VIEW_DETAIL ? ui_find_request(g_ui.request, NULL) : NULL;
    if (item == NULL) {
        return;
    }
    cJSON_AddStringToObject(screen, "request", item->request_id);
    cJSON_AddStringToObject(screen, "text", ui_request_summary(item));
    cJSON_AddBoolToObject(screen, "canAnswer", ui_can_answer(item));
    cJSON_AddNumberToObject(screen, "focus", g_ui.focus);
    cJSON_AddNumberToObject(screen, "items", ui_item_count(item));
    if (item->is_question) {
        cJSON_AddNumberToObject(screen, "question", ui_question_index(item));
    }
    if (g_ui.view != VIEW_REQUEST || g_ui.focus == 0) {
        return;
    }
    const ui_item_t target = ui_item_at(item, g_ui.focus);
    cJSON_AddStringToObject(screen, "item",
                            target.kind == UI_ITEM_OPTION ? ui_option_label(target.option) : KINDS[target.kind]);
    cJSON_AddStringToObject(screen, "lock", LOCKS[ui_item_lock(item, &target)]);
    cJSON_AddBoolToObject(screen, "hold", ui_needs_hold(item, &target));
}

/* What the user sees, and the last answer sent. */
static void report(void)
{
    static const char *const VIEWS[] = {
        "dial", "request", "detail", "sent", "resolved", "thread", "settings", "adjust", "info",
    };
    static int s_reported;
    cJSON *screen = cJSON_CreateObject();
    cJSON_AddStringToObject(screen, "view", VIEWS[g_ui.view]);
    add_request(screen);
    const knob_thread_t *thread = g_ui.view == VIEW_THREAD ? ui_open_thread() : NULL;
    if (thread != NULL) {
        cJSON_AddStringToObject(screen, "thread", thread->id);
        cJSON_AddBoolToObject(screen, "canStop", ui_can_stop(thread) && g_ui.stopping == 0);
    }
    if (g_ui.toast_until != 0) {
        cJSON_AddStringToObject(screen, "toast", g_ui.toast_text);
    }
    cJSON_AddBoolToObject(screen, "sending", g_ui.sending != 0 || g_ui.stopping != 0);
    cJSON_AddNumberToObject(screen, "sent", g_sent_count);
    if (g_sent_count != s_reported) {
        cJSON_AddRawToObject(screen, "response", g_sent);
        s_reported = g_sent_count;
    }
    char *text = cJSON_PrintUnformatted(screen);
    puts(text);
    fflush(stdout);
    cJSON_free(text);
    cJSON_Delete(screen);
}

static void obey(char *line)
{
    int n[4];
    if (strncmp(line, "message ", 8) == 0) {
        receive(line + 8);
    } else if (sscanf(line, "link %d", n) == 1) {
        ui_set_link(n[0] ? UI_LINK_OK : UI_LINK_BRIDGE, 0);
    } else if (sscanf(line, "knob %d", n) == 1) {
        ui_knob(n[0]);
        run(200);
    } else if (strcmp(line, "button") == 0) {
        ui_button(false);
        run(200);
    } else if (sscanf(line, "down %d %d %d", n, n + 1, n + 2) == 3) {
        finger_down(n[0], n[1]);
        finger_stays(n[0], n[1], n[2] - 10);
    } else if (sscanf(line, "stay %d %d %d", n, n + 1, n + 2) == 3) {
        finger_stays(n[0], n[1], n[2]);
    } else if (strcmp(line, "up") == 0) {
        finger_up();
    } else if (sscanf(line, "drag %d %d %d %d", n, n + 1, n + 2, n + 3) == 4) {
        touch(n[0], n[1], n[2], n[3], 150);
    } else if (sscanf(line, "run %d", n) == 1) {
        run(n[0]);
    } else {
        fail("unknown command", line);
    }
}

void link_session(void)
{
    char *line = NULL;
    size_t capacity = 0;
    ssize_t length;
    while ((length = getline(&line, &capacity, stdin)) > 0) {
        line[strcspn(line, "\n")] = '\0';
        obey(line);
        report();
    }
    free(line);
}
