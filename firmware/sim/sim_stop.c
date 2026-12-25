/* Stopping a working agent: it takes a long press, and only on the work that is shown. */
#include <stdio.h>
#include <string.h>
#include "sim.h"
#include "ui_private.h"

#define STATE_FROM(source, status, extra) \
    "{\"type\":\"state\",\"source\":\"" source "\",\"threads\":[{\"id\":\"t2\",\"project\":\"webapp\"," \
    "\"title\":\"Move the mobile backend to Go\",\"provider\":\"codex\",\"status\":\"" status "\"" extra "}]," \
    "\"waiting\":[]}"
#define STATE(status, extra) STATE_FROM("online", status, extra)
#define RUNNING STATE("running", ",\"since\":\"2026-12-24T16:30:00Z\",\"stopId\":\"turn-1\"")
#define NEXT    STATE("running", ",\"since\":\"2026-12-24T16:40:00Z\",\"stopId\":\"turn-2\"")
#define FINISHED STATE("done", ",\"unread\":true")

static int s_expected;

static void open_thread(const char *json)
{
    ui_set_link(UI_LINK_OK, 0);
    while (g_ui.view != VIEW_DIAL) {
        ui_button(false);
        run(100);
    }
    state(json);
    run(3100);
    ui_knob(1);
    run(400);
    tap(233, 233);
    if (g_ui.view != VIEW_THREAD) {
        fail("stopping", "the thread doesn't open");
    }
    s_expected = g_sent_count;
    g_cues[0] = '\0';
}

static void hold_stop(int ms)
{
    for (int elapsed = 0; elapsed < ms; elapsed += 10) {
        (void)ui_touch(1, 233, 373);
        run(10);
    }
}

static void release(void)
{
    (void)ui_touch(0, 0, 0);
    run(300);
}

static void expect_none(const char *what)
{
    if (g_sent_count != s_expected) {
        fail(what, "a command was sent");
        s_expected = g_sent_count;
    }
}

static void expect_stop(const char *what, const char *stop_id)
{
    char text[128];
    snprintf(text, sizeof(text), "{\"type\":\"stop\",\"responseId\":%u,\"threadId\":\"t2\",\"stopId\":\"%s\"}",
             (unsigned)g_sent_id, stop_id);
    if (g_sent_count != s_expected + 1 || strcmp(text, g_sent) != 0) {
        printf("  expected %s\n  sent     %s\n", text, g_sent);
        fail(what, "the command was not sent, or it is not the right one");
    }
    s_expected = g_sent_count;
}

void stop_scenes(void)
{
    open_thread(RUNNING);
    save("thread-working");
    tap(233, 373);
    expect_none("a tap is not enough");
    expect_cues("a tap is not enough", "wall");
    hold_stop(1100);
    save("stop-held");
    release();
    expect_none("interrupted press");
    hold_stop(1300);
    release();
    expect_stop("completed press", "turn-1");
    save("stop-sent");
    hold_stop(1300);
    release();
    expect_none("a second press while waiting");
    ui_result(g_sent_id, KNOB_RESULT_OK, "T3");
    run(400);
    save("stop-done");
    if (g_ui.view != VIEW_SENT) {
        fail("stopping", "the outcome is not shown");
    }

    /* The work ends, or another one starts, under the finger. */
    open_thread(RUNNING);
    hold_stop(600);
    state(FINISHED);
    hold_stop(1300);
    release();
    expect_none("it ends during the press");
    if (g_ui.view != VIEW_THREAD) {
        fail("it ends during the press", "the release pressed \"Seen\"");
    }
    open_thread(RUNNING);
    hold_stop(600);
    state(NEXT);
    hold_stop(1300);
    release();
    expect_none("another work starts during the press");
    run(800);
    hold_stop(1300);
    release();
    expect_stop("then the new one is stopped", "turn-2");
    ui_result(g_sent_id, KNOB_RESULT_RESOLVED, "T3");
    run(100);
    save("stop-already-done");

    static const struct {
        knob_result_t code;
        const char *name;
    } CODES[] = { { KNOB_RESULT_CHANGED, "stop-changed" }, { KNOB_RESULT_ERROR, "stop-not-sent" } };
    for (size_t i = 0; i < sizeof(CODES) / sizeof(CODES[0]); ++i) {
        open_thread(RUNNING);
        hold_stop(1300);
        release();
        expect_stop("completed press", "turn-1");
        g_cues[0] = '\0';
        ui_result(g_sent_id, CODES[i].code, "T3");
        run(100);
        save(CODES[i].name);
        expect_cues(CODES[i].name, "not-sent");
        run(60000);
        expect_none("it doesn't repeat by itself");
    }

    /* No outcome, or the connection drops. */
    open_thread(RUNNING);
    hold_stop(1300);
    release();
    expect_stop("completed press", "turn-1");
    run(5200);
    if (g_ui.stopping != 0) {
        fail("no outcome", "it is still waiting");
    }
    open_thread(RUNNING);
    hold_stop(1300);
    release();
    expect_stop("completed press", "turn-1");
    ui_set_link(UI_LINK_BRIDGE, 1000);
    run(1000);
    ui_set_link(UI_LINK_OK, 0);
    state(RUNNING);
    run(10000);
    expect_none("after the connection comes back");

    /* The button is there only if the bridge says the agent can be stopped. */
    static const char *const CANNOT[] = {
        STATE("running", ""), STATE_FROM("offline", "running", ",\"stopId\":\"turn-1\""),
        STATE("idle", ",\"stopId\":\"turn-1\""), STATE("error", ",\"stopId\":\"turn-1\""),
    };
    for (size_t i = 0; i < sizeof(CANNOT) / sizeof(CANNOT[0]); ++i) {
        open_thread(CANNOT[i]);
        hold_stop(1400);
        release();
        expect_none("it can't be stopped");
    }
    while (g_ui.view != VIEW_DIAL) {
        ui_button(false);
        run(100);
    }
}
