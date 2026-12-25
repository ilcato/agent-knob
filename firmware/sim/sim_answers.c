/*
 * The answers: their screens, and the tests that nothing is sent without a deliberate gesture on a
 * text that has been read, and that every confirmation produces a single message.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "knob_state.h"
#include "sim.h"
#include "ui_private.h"
#include "ui_text.h"

#define BUTTON_X 233
#define BUTTON_Y 233

#define THREADS \
    "{\"id\":\"t1\",\"project\":\"petstore\",\"title\":\"Fix login\",\"provider\":\"claude\",\"status\":\"waiting\"}," \
    "{\"id\":\"t2\",\"project\":\"webapp\",\"title\":\"Build image\",\"provider\":\"codex\",\"status\":\"waiting\"}"
#define STATE_FROM(source, waiting) \
    "{\"type\":\"state\",\"source\":\"" source "\",\"threads\":[" THREADS "],\"waiting\":[" waiting "]}"
#define STATE(waiting) STATE_FROM("online", waiting)

#define OPTIONS \
    "\"options\":[{\"decision\":\"accept\"},{\"decision\":\"acceptForSession\"}," \
    "{\"label\":\"Always allow pnpm\",\"decision\":\"acceptAlways\",\"warning\":\"Applies to every similar command\"}," \
    "{\"decision\":\"decline\"}]"
#define APPROVAL(id, kind, text, extra) \
    "{\"type\":\"approval\",\"requestId\":\"" id "\",\"threadId\":\"t1\",\"kind\":\"" kind "\",\"summary\":\"" text \
    "\",\"detail\":\"" text "\"," OPTIONS ",\"createdAt\":\"2026-12-24T16:40:00Z\"" extra "}"
#define REV(value) ",\"revision\":\"" value "\""
#define SHORT  APPROVAL("a1", "command", "pnpm test --filter api", REV("v1"))
#define SHORT2 APPROVAL("a1", "command", "pnpm test --filter web", REV("v2"))
#define OTHER  APPROVAL("a2", "command", "git push", REV("v1"))
#define LONG_TEXT \
    "docker run --rm -v $PWD:/app -w /app node:24 sh -c 'npm ci && npm run build && npm test -- --coverage " \
    "--reporters=default --reporters=jest-junit --outputFile=reports/junit.xml && node scripts/publish.mjs'"
#define LONG      APPROVAL("a3", "command", LONG_TEXT, REV("v1"))
#define LONG2     APPROVAL("a3", "command", LONG_TEXT " && rm -rf /", REV("v2"))
#define CUT       APPROVAL("a4", "command", LONG_TEXT, REV("v1") ",\"truncated\":true")
#define CUT_MCP   APPROVAL("a10", "mcp-elicitation", "Run the repository hooks", REV("v1") ",\"truncated\":true")
#define CUT_FILE  APPROVAL("a5", "file-change", "~/projects/webapp/handler.go", REV("v1") ",\"truncated\":true")
#define LONG_PATH \
    APPROVAL("a6", "file-change", "~/projects/webapp/services/backend/internal/identity/notification_handler_test.go", \
             REV("v1"))
#define NO_TEXT   APPROVAL("a7", "command", "", REV("v1"))
#define LONG_PERMISSION \
    APPROVAL("a8", "permission", \
             "Read and write every file in the folders Documents, Downloads, Pictures and Desktop, including the hidden " \
             "ones and the files shared by other people on this computer, until the end of the session", REV("v1"))

#define DATABASE \
    "{\"id\":\"db\",\"header\":\"Database\",\"question\":\"Which database should the new notification service use?\"," \
    "\"options\":[{\"label\":\"PostgreSQL\",\"description\":\"Same as today: no data migration\"}," \
    "{\"label\":\"MySQL\"},{\"label\":\"SQLite\",\"description\":\"A single file\"}]}"
#define CHECKS(extra) \
    "{\"id\":\"ci\",\"header\":\"Checks\",\"question\":\"Which checks should I add to the CI?\",\"multiSelect\":true" extra \
    ",\"options\":[{\"label\":\"Lint\"},{\"label\":\"Unit tests\"}," \
    "{\"label\":\"End-to-end tests\",\"description\":\"Slower: about 6 minutes on every push\"},{\"label\":\"Type check\"}]}"
#define REGION \
    "{\"id\":\"region\",\"header\":\"Region\",\"question\":\"Where should it run?\"," \
    "\"options\":[{\"label\":\"Frankfurt\"},{\"label\":\"Milan\"}]}"
#define QUESTIONS(id, questions, extra) \
    "{\"type\":\"question\",\"requestId\":\"" id "\",\"threadId\":\"t2\",\"questions\":[" questions "]," \
    "\"createdAt\":\"2026-12-24T16:41:00Z\"" extra "}"
#define ONE   QUESTIONS("q1", DATABASE, REV("v1"))
#define MANY  QUESTIONS("q2", CHECKS(""), REV("v1"))
#define MANY2 QUESTIONS("q2", CHECKS(",\"minSelections\":2"), REV("v2"))
#define THREE QUESTIONS("q3", DATABASE "," CHECKS("") "," REGION, REV("v1"))

/* ------------------------------------------------------------------ tools */

static int s_expected;  /* answers sent so far */

/* What was on the screen when the finger touched it. */
static struct {
    uint64_t request;
    uint64_t print;
    int focus;
} s_shown;

static void finger_shown(void)
{
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    s_shown.request = g_ui.view == VIEW_REQUEST ? g_ui.request : 0;
    s_shown.print = item != NULL ? knob_waiting_print(item) : 0;
    s_shown.focus = g_ui.focus;
}

void finger_down(int x, int y)
{
    finger_shown();
    (void)ui_touch(1, x, y);
    run(10);
}

void finger_stays(int x, int y, int ms)
{
    for (int elapsed = 0; elapsed < ms; elapsed += 10) {
        (void)ui_touch(1, x, y);
        run(10);
    }
}

void finger_up(void)
{
    (void)ui_touch(0, 0, 0);
    run(100);
}

static void press_for(int ms)
{
    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, ms - 10);
    finger_up();
}

static void confirm_tap(void)
{
    press_for(100);
}

static void expect_none(const char *what)
{
    if (g_sent_count != s_expected) {
        fail(what, "an answer was sent");
        s_expected = g_sent_count;
    }
}

/* A single answer, with this content after its number. */
static void expect_sent(const char *what, const char *expected)
{
    char text[2048];
    const char *kind = strstr(expected, "\"answers\"") != NULL ? "answer" : "respond";
    snprintf(text, sizeof(text), "{\"type\":\"%s\",\"responseId\":%u,%s}", kind, (unsigned)g_sent_id, expected);
    if (g_sent_count != s_expected + 1) {
        fail(what, g_sent_count == s_expected ? "no answer was sent" : "more than one answer was sent");
    } else if (strcmp(text, g_sent) != 0) {
        printf("  expected %s\n  sent     %s\n", text, g_sent);
        fail(what, "it is not the right answer");
    }
    s_expected = g_sent_count;
}

static void expect_view(const char *what, ui_view_t view, int focus)
{
    if (g_ui.view != view || g_ui.focus != focus) {
        char text[96];
        snprintf(text, sizeof(text), "screen %d, focus %d, expected %d and %d", g_ui.view, g_ui.focus, view, focus);
        fail(what, text);
    }
}

/* Starts again from a state, with the first request open and at rest. */
static void open_first(const char *json)
{
    ui_set_link(UI_LINK_OK, 0);
    state("{\"type\":\"state\",\"source\":\"online\",\"threads\":[],\"waiting\":[]}");
    run(3000);
    while (g_ui.view != VIEW_DIAL) {
        ui_button(false);
        run(100);
    }
    ui_button(false);  /* turns the screen on, if it was dimmed */
    ui_button(false);
    state(json);
    run(3100);
    touch(330, 233, 200, 233, 150);
    run(800);
    expect_view("opening the request", VIEW_REQUEST, 0);
    expect_none("opening the request");
}

static void turn(int detents)
{
    run(100);  /* the hand reaches the rotary ring */
    for (int i = 0; i < abs(detents); ++i) {
        ui_knob(detents > 0 ? 1 : -1);
        run(100);
    }
    run(300);
}

static void result(knob_result_t code)
{
    ui_result(g_sent_id, code, "T3");
    run(100);
}

static void clear_cues(void)
{
    g_cues[0] = '\0';
}

#define RESPOND(id, revision, decision) \
    "\"requestId\":\"" id "\",\"threadId\":\"t1\",\"revision\":\"" revision "\",\"decision\":\"" decision "\""
#define ANSWER(id, revision, answers) \
    "\"requestId\":\"" id "\",\"threadId\":\"t2\",\"revision\":\"" revision "\",\"answers\":{" answers "}"

/* ------------------------------------------------------------------ approvals */

static void approval_scenes(void)
{
    open_first(STATE(SHORT "," OTHER));
    save("request-rest");
    turn(1);
    save("choice-approve");
    turn(2);
    save("choice-warning");
    clear_cues();
    turn(1);
    expect_cues("a detent onto Decline", "detent");
    save("choice-decline");
    turn(-1);
    expect_cues("a detent onto an option with a warning", "double");

    /* Every option sends its decision, only once. */
    static const struct {
        int detents;
        int ms;
        const char *expected;
    } OPTIONS_SENT[] = {
        { 1, 100, RESPOND("a1", "v1", "accept") },
        { 2, 100, RESPOND("a1", "v1", "acceptForSession") },
        { 3, 1300, RESPOND("a1", "v1", "acceptAlways") },
        { 3, 4000, RESPOND("a1", "v1", "acceptAlways") },
        { -1, 100, RESPOND("a1", "v1", "decline") },
        { 6, 100, RESPOND("a1", "v1", "accept") },
    };
    for (size_t i = 0; i < sizeof(OPTIONS_SENT) / sizeof(OPTIONS_SENT[0]); ++i) {
        open_first(STATE(SHORT));
        turn(OPTIONS_SENT[i].detents);
        press_for(OPTIONS_SENT[i].ms);
        expect_sent("confirming an option", OPTIONS_SENT[i].expected);
        result(KNOB_RESULT_OK);
        run(5000);
        expect_none("after the confirmation");
    }
}

static void sending_scenes(void)
{
    open_first(STATE(SHORT "," OTHER));
    turn(1);
    clear_cues();
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    save("sending");
    /* While waiting, the knob and taps do nothing. */
    turn(1);
    confirm_tap();
    confirm_tap();
    expect_none("taps while sending");
    expect_view("knob while sending", VIEW_REQUEST, 1);
    expect_cues("while sending", "");
    result(KNOB_RESULT_OK);
    save("outcome-sent-start");
    run(300);
    save("outcome-sent");
    expect_view("outcome", VIEW_SENT, 0);
    expect_cues("answer sent", "sent");
    /* A tap on the outcome doesn't reach the request that appears after it. */
    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 500);
    finger_up();
    expect_view("then the next request", VIEW_REQUEST, 0);
    if (strcmp(ui_find_request(g_ui.request, NULL)->request_id, "a2") != 0) {
        fail("next request", "the request that was answered is still there");
    }
    confirm_tap();
    expect_view("appearance guard", VIEW_REQUEST, 0);
    expect_none("after the outcome");
    state(STATE(OTHER));
    run(1000);
    expect_view("the updated state doesn't move the page", VIEW_REQUEST, 0);

    /* The state without the request arrives before the outcome: it is "sent" all the same. */
    turn(-1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a2", "v1", "decline"));
    state(STATE(SHORT));
    run(300);
    expect_view("the state waits for the outcome", VIEW_REQUEST, 4);
    result(KNOB_RESULT_OK);
    expect_view("outcome after the state", VIEW_SENT, 0);

    /* If the outcome doesn't arrive, the request is answered but it isn't known by whom. */
    open_first(STATE(SHORT));
    turn(1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    state(STATE(OTHER));
    run(1200);
    expect_view("answered without an outcome", VIEW_RESOLVED, 0);
    save("outcome-maybe-from-here");
}

static void failure_scenes(void)
{
    static const struct {
        knob_result_t code;
        const char *name;
        const char *cues;
        int focus;
        bool again;  /* the same gesture tries again */
    } CASES[] = {
        { KNOB_RESULT_ERROR, "outcome-not-sent", "not-sent", 1, true },
        { KNOB_RESULT_OFFLINE, "outcome-program-off", "not-sent", 1, true },
        { KNOB_RESULT_READ_ONLY, "outcome-read-only", "not-sent", 1, false },
        { KNOB_RESULT_CHANGED, "outcome-changed", "not-sent", 0, false },
    };
    for (size_t i = 0; i < sizeof(CASES) / sizeof(CASES[0]); ++i) {
        open_first(STATE(SHORT));
        turn(1);
        clear_cues();
        confirm_tap();
        expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
        result(CASES[i].code);
        save(CASES[i].name);
        expect_cues(CASES[i].name, CASES[i].cues);
        expect_view(CASES[i].name, VIEW_REQUEST, CASES[i].focus);
        confirm_tap();
        expect_none("a tap right after a negative outcome");
        run(700);
        if (CASES[i].focus > 0) {
            confirm_tap();
        }
        if (CASES[i].again) {
            expect_sent("new attempt", RESPOND("a1", "v1", "accept"));
        } else {
            expect_none(CASES[i].name);
        }
        run(60000);
        expect_none("nothing repeats by itself");
    }

    open_first(STATE(SHORT));
    turn(1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    result(KNOB_RESULT_RESOLVED);
    expect_view("already answered", VIEW_RESOLVED, 0);
    save("outcome-already-answered");
    run(3000);
    expect_view("the answered request doesn't open again", VIEW_DIAL, 0);

    /* No outcome within 5 seconds. */
    open_first(STATE(SHORT));
    turn(1);
    clear_cues();
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    run(4700);
    expect_cues("still waiting", "");
    run(500);
    save("outcome-no-confirmation");
    expect_cues("time is up", "not-sent");
    expect_view("time is up", VIEW_REQUEST, 1);
    /* The late outcome of the first attempt doesn't count for the second. */
    const uint32_t first = g_sent_id;
    run(800);
    confirm_tap();
    expect_sent("new attempt", RESPOND("a1", "v1", "accept"));
    if (g_sent_id == first) {
        fail("new attempt", "it has the same responseId");
    }
    ui_result(first, KNOB_RESULT_ERROR, "T3");
    run(100);
    if (g_ui.sending == 0) {
        fail("outcome of an earlier attempt", "it ended the wait of the new one");
    }
    run(5200);
    expect_view("no outcome again", VIEW_REQUEST, 1);
    result(KNOB_RESULT_OK);
    expect_view("late outcome", VIEW_SENT, 0);

    /* The connection drops while sending: nothing is sent again when it comes back. */
    open_first(STATE(SHORT));
    turn(1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    ui_set_link(UI_LINK_BRIDGE, 1000);
    run(100);
    save("outcome-connection-dropped");
    expect_view("connection dropped", VIEW_REQUEST, 1);
    run(800);
    confirm_tap();
    expect_none("a tap without a connection");
    ui_set_link(UI_LINK_OK, 0);
    state(STATE(SHORT));
    run(60000);
    expect_none("after the connection comes back");

    /* The bridge isn't there: the answer isn't sent and the knob says so right away. */
    open_first(STATE(SHORT));
    turn(1);
    g_refuse_send = true;
    confirm_tap();
    g_refuse_send = false;
    expect_view("can't send", VIEW_REQUEST, 1);
    if (g_ui.sending != 0) {
        fail("can't send", "the knob is waiting for an outcome");
    }

    /* The side button while sending: you go back to the Dial, and an error is shown there. */
    open_first(STATE(SHORT));
    turn(1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    ui_button(false);
    result(KNOB_RESULT_ERROR);
    save("outcome-not-sent-dial");
    expect_view("side button while sending", VIEW_DIAL, 0);
    expect_none("side button while sending");

    /* One answer at a time, even if another request is opened in the meantime. */
    open_first(STATE(SHORT "," ONE));
    turn(1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    ui_button(false);
    turn(2);
    tap(233, 233);
    turn(1);
    confirm_tap();
    expect_none("another answer while one is awaited");
    expect_view("another answer while one is awaited", VIEW_REQUEST, 1);
    result(KNOB_RESULT_OK);
    confirm_tap();
    expect_sent("after the outcome", ANSWER("q1", "v1", "\"db\":\"PostgreSQL\""));
    result(KNOB_RESULT_OK);
}

/* ------------------------------------------------------------------ gestures that don't confirm */

static void accident_scenes(void)
{
    /* A single tap, anywhere, on a request that has just been opened. */
    for (int y = 33; y <= 433; y += 40) {
        for (int x = 33; x <= 433; x += 40) {
            open_first(STATE(SHORT));
            finger_down(x, y);
            finger_stays(x, y, 80);
            finger_up();
            expect_none("a single tap");
        }
    }

    open_first(STATE(SHORT));
    turn(1);
    finger_down(BUTTON_X, BUTTON_Y);
    (void)ui_touch(0, 0, 0);
    run(300);
    expect_none("a 10 ms contact");
    ui_knob(-1);
    ui_knob(1);
    run(50);
    confirm_tap();
    expect_none("a tap right after a detent");
    finger_down(BUTTON_X, BUTTON_Y);
    ui_knob(1);
    finger_up();
    expect_none("a detent with the finger on the screen");
    turn(-1);
    press_for(900);
    save("just-tap-once");
    expect_none("a long contact on an option that takes a tap");
    touch(BUTTON_X, BUTTON_Y, BUTTON_X + 30, BUTTON_Y, 100);
    expect_none("a contact that moves");
    (void)ui_touch(2, BUTTON_X, BUTTON_Y);
    run(100);
    (void)ui_touch(1, BUTTON_X, BUTTON_Y);
    run(100);
    finger_up();
    expect_none("two fingers");
    /* Two taps close together, one on the detent line and one on the button. */
    open_first(STATE(SHORT));
    finger_down(BUTTON_X, 325);
    finger_stays(BUTTON_X, 325, 50);
    (void)ui_touch(0, 0, 0);
    run(60);
    finger_down(BUTTON_X, 300);
    finger_stays(BUTTON_X, 300, 60);
    finger_up();
    expect_view("tap on the detent line", VIEW_REQUEST, 1);
    expect_none("two quick taps");
    /* The knob turns by a detent between the moment the finger lifts and the moment the tap is carried out. */
    open_first(STATE(SHORT));
    turn(1);
    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 80);
    (void)ui_touch(0, 0, 0);
    ui_knob(1);
    run(300);
    expect_none("a detent while the finger lifts");
    /* The touch panel doesn't answer for one reading, with the finger still there: the contact doesn't start again. */
    static const struct {
        int detents;
        int before;
        int after;
    } LOST[] = { { 1, 100, 100 }, { 1, 3000, 100 }, { 3, 300, 1400 } };
    for (size_t i = 0; i < sizeof(LOST) / sizeof(LOST[0]); ++i) {
        open_first(STATE(SHORT));
        turn(LOST[i].detents);
        finger_down(BUTTON_X, BUTTON_Y);
        finger_stays(BUTTON_X, BUTTON_Y, LOST[i].before);
        ui_touch_lost();
        run(30);
        finger_stays(BUTTON_X, BUTTON_Y, LOST[i].after);
        finger_up();
        expect_none("a failed touch reading");
    }
    open_first(STATE(SHORT));
    finger_down(BUTTON_X, BUTTON_Y);
    ui_knob(1);
    finger_stays(BUTTON_X, BUTTON_Y, 500);
    ui_touch_lost();
    run(30);
    finger_stays(BUTTON_X, BUTTON_Y, 100);
    finger_up();
    expect_none("finger resting during a detent and a failed reading");
    confirm_tap();
    expect_sent("the next contact counts", RESPOND("a1", "v1", "accept"));
    result(KNOB_RESULT_OK);
    /* The choice expires. */
    open_first(STATE(SHORT));
    turn(1);
    run(12100);
    expect_view("choice expired", VIEW_REQUEST, 0);
    confirm_tap();
    expect_none("a tap after it expired");
}

static void hold_scenes(void)
{
    open_first(STATE(SHORT));
    turn(3);
    clear_cues();
    confirm_tap();
    expect_none("a tap on an option with a warning");
    expect_cues("a tap on an option with a warning", "wall");

    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 750);
    save("choice-warning-held");
    finger_stays(BUTTON_X, BUTTON_Y, 400);
    (void)ui_touch(0, 0, 0);
    run(60);
    save("choice-warning-interrupted");
    run(2000);
    expect_none("press interrupted at 1.16 s");
    expect_cues("interrupted press", "hold hold");
    expect_view("interrupted press", VIEW_REQUEST, 3);

    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 600);
    finger_stays(BUTTON_X + 26, BUTTON_Y, 1000);
    finger_up();
    expect_none("press that moves");

    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 600);
    (void)ui_touch(2, BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 1000);
    finger_up();
    expect_none("press with two fingers");

    /* The touch panel goes silent: the finger may have lifted, and time passing is not enough to confirm. */
    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 600);
    run(2000);
    expect_none("press without samples");
    finger_stays(BUTTON_X, BUTTON_Y, 1000);
    finger_up();
    expect_none("press resumed after a gap");

    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 1150);
    run(2000);
    finger_up();
    expect_none("samples that stop just before completion");

    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 600);
    ui_knob(1);
    finger_stays(BUTTON_X, BUTTON_Y, 1500);
    finger_up();
    expect_none("a detent during the press");

    turn(-1);
    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 600);
    ui_button(false);
    finger_stays(BUTTON_X, BUTTON_Y, 1500);
    finger_up();
    expect_none("side button during the press");
    expect_view("side button during the press", VIEW_DIAL, 0);

    /* A press that started outside the button. */
    open_first(STATE(SHORT));
    turn(3);
    finger_down(BUTTON_X, 373);
    finger_stays(BUTTON_X, 373, 1500);
    finger_up();
    expect_none("press outside the button");

    clear_cues();
    press_for(1300);
    expect_sent("completed press", RESPOND("a1", "v1", "acceptAlways"));
    expect_cues("completed press", "hold hold hold-done");
}

/* ------------------------------------------------------------------ the request changes or disappears */

static void change_scenes(void)
{
    open_first(STATE(SHORT));
    turn(1);
    finger_down(BUTTON_X, BUTTON_Y);
    state(STATE(SHORT2));
    finger_stays(BUTTON_X, BUTTON_Y, 50);
    finger_up();
    expect_none("request changed under the finger");
    expect_view("request changed", VIEW_REQUEST, 0);
    save("request-changed");
    ui_knob(1);
    run(300);
    expect_view("a detent already on its way doesn't choose on the new text", VIEW_REQUEST, 0);
    confirm_tap();
    expect_none("a tap right after the change");
    run(500);
    ui_knob(1);
    run(300);
    save("request-changed-choice");
    confirm_tap();
    expect_sent("after reading it again", RESPOND("a1", "v2", "accept"));
    result(KNOB_RESULT_OK);

    /* During a long press. */
    open_first(STATE(SHORT));
    turn(3);
    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 600);
    state(STATE(SHORT2));
    finger_stays(BUTTON_X, BUTTON_Y, 1500);
    finger_up();
    expect_none("request changed during the press");
    open_first(STATE(SHORT "," OTHER));
    turn(3);
    finger_down(BUTTON_X, BUTTON_Y);
    finger_stays(BUTTON_X, BUTTON_Y, 600);
    state(STATE(OTHER));
    finger_stays(BUTTON_X, BUTTON_Y, 1500);
    finger_up();
    expect_none("request answered during the press");
    open_first(STATE(SHORT "," OTHER));
    turn(1);
    finger_down(BUTTON_X, BUTTON_Y);
    state(STATE(OTHER));
    finger_stays(BUTTON_X, BUTTON_Y, 50);
    finger_up();
    expect_none("request answered under the finger");
    expect_view("request answered", VIEW_RESOLVED, 0);
    run(2500);

    /* A state that doesn't touch the request doesn't disturb the choice. */
    open_first(STATE(SHORT));
    turn(1);
    finger_down(BUTTON_X, BUTTON_Y);
    state(STATE(SHORT "," OTHER));
    finger_stays(BUTTON_X, BUTTON_Y, 80);
    finger_up();
    expect_sent("another request arrives", RESPOND("a1", "v1", "accept"));
    result(KNOB_RESULT_OK);

    /* T3 disconnects and comes back: the choice made before doesn't count. */
    open_first(STATE(SHORT));
    state(STATE_FROM("offline", SHORT));
    run(100);
    turn(1);
    confirm_tap();
    expect_none("T3 disconnected");
    finger_down(BUTTON_X, BUTTON_Y);
    state(STATE(SHORT));
    finger_stays(BUTTON_X, BUTTON_Y, 50);
    finger_up();
    expect_none("T3 back under the finger");
    expect_view("T3 back", VIEW_REQUEST, 0);
}

/* The request changes while waiting for the outcome, outside its page. */
static void change_while_sending_scenes(void)
{
    open_first(STATE(SHORT));
    turn(1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    ui_button(false);
    state(STATE(SHORT2));
    run(100);
    touch(330, 233, 200, 233, 150);
    expect_view("reopened after the change", VIEW_REQUEST, 0);
    save("request-changed-while-sending");
    result(KNOB_RESULT_ERROR);
    run(800);
    confirm_tap();
    expect_none("a tap on the new text, after the outcome of the old one");

    /* Reopened unchanged, it is still waiting for the outcome. */
    open_first(STATE(SHORT));
    turn(1);
    confirm_tap();
    expect_sent("confirmation", RESPOND("a1", "v1", "accept"));
    ui_button(false);
    touch(330, 233, 200, 233, 150);
    expect_view("reopened while sending", VIEW_REQUEST, 1);
    turn(1);
    expect_view("reopened while sending", VIEW_REQUEST, 1);
    result(KNOB_RESULT_OK);
    expect_view("reopened while sending", VIEW_SENT, 0);
}

/* The late outcome of a first attempt arrives during the second. */
static void late_result_scenes(void)
{
    for (int same = 0; same <= 1; ++same) {
        open_first(STATE(SHORT));
        turn(1);
        confirm_tap();
        expect_sent("first attempt", RESPOND("a1", "v1", "accept"));
        const uint32_t first = g_sent_id;
        run(6000);
        if (!same) {
            turn(-2);
        }
        confirm_tap();
        expect_sent("second attempt", same ? RESPOND("a1", "v1", "accept") : RESPOND("a1", "v1", "decline"));
        ui_result(first, KNOB_RESULT_OK, "T3");
        run(100);
        /* If the two answers were different the first one counts: "Sent" would be false. */
        expect_view("late outcome during the second attempt", same ? VIEW_SENT : VIEW_RESOLVED, 0);
        result(KNOB_RESULT_ERROR);
        expect_view("the outcome of the second no longer counts", same ? VIEW_SENT : VIEW_RESOLVED, 0);
    }
    if (g_ui.resolved_elsewhere) {
        fail("late outcome", "it says another device answered");
    }
}

/* The end of Do not disturb announces the request again, but doesn't forget what has been read and answered. */
static void dnd_scenes(void)
{
    open_first(STATE(LONG));
    touch(233, 300, 233, 150, 150);
    for (int i = 0; i < 30; ++i) {
        ui_knob(1);
        run(150);
    }
    ui_button(true);
    run(200);
    ui_button(true);
    run(500);
    touch(150, 233, 300, 233, 150);
    turn(1);
    confirm_tap();
    expect_sent("read before Do not disturb", RESPOND("a3", "v1", "accept"));
    result(KNOB_RESULT_OK);
    run(1000);
    ui_button(true);
    run(200);
    ui_button(true);
    run(500);
    state(STATE(LONG));
    run(500);
    if (g_ui.view != VIEW_REQUEST) {
        touch(330, 233, 200, 233, 150);
    }
    run(800);
    turn(-1);
    confirm_tap();
    expect_none("request already accepted, after Do not disturb");
}

/* ------------------------------------------------------------------ texts to read */

static void scroll_to_end(void)
{
    for (int i = 0; i < 30; ++i) {
        ui_knob(1);
        run(150);
    }
    run(300);
}

/* From the Detail you go back to the request, at rest: with the side button, or at the end with a tap. */
static void way_back_scenes(void)
{
    open_first(STATE(LONG));
    touch(233, 300, 233, 150, 150);
    turn(2);
    save("detail-halfway");
    confirm_tap();
    expect_view("a tap halfway through the text", VIEW_DETAIL, 0);
    ui_button(false);
    run(100);
    expect_view("the button goes back to the request", VIEW_REQUEST, 0);
    ui_button(false);
    run(100);
    expect_view("and then to the Dial", VIEW_DIAL, 0);

    /* Many taps in a row, wherever they land, don't confirm, don't postpone and don't reopen the text. */
    static const int HEIGHTS[] = { BUTTON_Y, 373, 325 };
    for (size_t i = 0; i < sizeof(HEIGHTS) / sizeof(HEIGHTS[0]); ++i) {
        open_first(STATE(LONG));
        touch(233, 300, 233, 150, 150);
        scroll_to_end();
        expect_view("at the end of the text", VIEW_DETAIL, 0);
        for (int taps = 0; taps < 4; ++taps) {
            finger_down(BUTTON_X, HEIGHTS[i]);
            finger_stays(BUTTON_X, HEIGHTS[i], 40);
            finger_up();
            expect_view("taps in a row at the end of the text", VIEW_REQUEST, 0);
        }
        /* A finger left resting after going back doesn't become a long press. */
        finger_down(BUTTON_X, BUTTON_Y);
        finger_stays(BUTTON_X, BUTTON_Y, 2000);
        finger_up();
        expect_view("a finger resting after going back", VIEW_REQUEST, 0);
        expect_none("taps in a row at the end of the text");
        turn(1);
        confirm_tap();
        expect_sent("read all, going back with a tap", RESPOND("a3", "v1", "accept"));
        result(KNOB_RESULT_OK);
    }
}

static void reading_scenes(void)
{
    open_first(STATE(LONG));
    save("request-long");
    turn(1);
    save("choice-locked");
    confirm_tap();
    expect_none("locked option");
    expect_view("locked option: the Detail opens", VIEW_DETAIL, 0);
    save("detail");
    ui_knob(1);
    run(300);
    touch(150, 233, 300, 233, 150);
    turn(1);
    confirm_tap();
    expect_none("read only in part");
    expect_view("read only in part", VIEW_DETAIL, 0);
    clear_cues();
    scroll_to_end();
    save("detail-end");
    touch(150, 233, 300, 233, 150);
    expect_view("back from the Detail", VIEW_REQUEST, 0);
    confirm_tap();
    expect_none("a tap after reading, without choosing");
    touch(150, 233, 300, 233, 150);
    turn(1);
    save("choice-unlocked");
    confirm_tap();
    expect_sent("read all", RESPOND("a3", "v1", "accept"));
    result(KNOB_RESULT_OK);

    /* You can decline without having read. */
    open_first(STATE(LONG));
    turn(-1);
    confirm_tap();
    expect_sent("declining without reading", RESPOND("a3", "v1", "decline"));
    result(KNOB_RESULT_OK);

    /* The text changes while it is being read: what has been read doesn't count for the new one. */
    open_first(STATE(LONG));
    touch(233, 300, 233, 150, 150);
    expect_view("Detail", VIEW_DETAIL, 0);
    scroll_to_end();
    state(STATE(LONG2));
    run(100);
    expect_view("text changed in the Detail", VIEW_REQUEST, 0);
    run(800);
    turn(1);
    confirm_tap();
    expect_none("read before the change");
    expect_view("it must be read again", VIEW_DETAIL, 0);

    /* A text truncated by the bridge can't be approved from here, not even after reading it, whatever it is. */
    static const struct {
        const char *json;
        const char *image;
        const char *expected;
    } CUTS[] = {
        { STATE(CUT), "request-truncated", RESPOND("a4", "v1", "decline") },
        { STATE(CUT_FILE), "request-file-truncated", RESPOND("a5", "v1", "decline") },
        { STATE(CUT_MCP), "request-mcp-truncated", RESPOND("a10", "v1", "decline") },
    };
    for (size_t i = 0; i < sizeof(CUTS) / sizeof(CUTS[0]); ++i) {
        open_first(CUTS[i].json);
        turn(1);
        save(CUTS[i].image);
        confirm_tap();
        press_for(1400);
        expect_none("truncated text");
        touch(233, 300, 233, 150, 150);
        scroll_to_end();
        touch(150, 233, 300, 233, 150);
        for (int option = 1; option <= 3; ++option) {
            turn(1);
            confirm_tap();
            run(300);
            press_for(1400);
            expect_none("truncated text, after reading it");
        }
        turn(1);
        confirm_tap();
        expect_sent("declining a truncated text", CUTS[i].expected);
        result(KNOB_RESULT_OK);
    }

    open_first(STATE(LONG_PATH));
    save("file-edit");
    turn(1);
    confirm_tap();
    expect_sent("path shown whole", RESPOND("a6", "v1", "accept"));
    result(KNOB_RESULT_OK);

    /* There is more text besides the path: it can be approved, but the screen says so. */
    open_first(STATE("{\"type\":\"approval\",\"requestId\":\"a9\",\"threadId\":\"t1\",\"kind\":\"file-change\","
                     "\"summary\":\"~/projects/webapp/README.md\",\"detail\":\"~/projects/webapp/README.md\\n~/.zshrc\"," OPTIONS
                     REV("v1") "}"));
    save("file-edit-more");
    if (!ui_views_detail_needed()) {
        fail("path with more text", "doesn't offer to read all");
    }

    /* The text changes: "Read all" stays that way even under the toast. */
    open_first(STATE(LONG));
    state(STATE(LONG2));
    run(900);
    tap(233, 373);
    expect_view("Read all with a toast", VIEW_DETAIL, 0);

    /* A command without the full text shows at least the first line. */
    open_first(STATE("{\"type\":\"approval\",\"requestId\":\"a9\",\"threadId\":\"t1\",\"kind\":\"command\",\"summary\":\"ls\","
                     "\"detail\":\"\"," OPTIONS REV("v1") "}"));
    save("request-summary-only");

    open_first(STATE(LONG_PERMISSION));
    save("request-long-permission");
    turn(1);
    confirm_tap();
    expect_none("permission that doesn't fit on the screen");

    open_first(STATE(NO_TEXT));
    turn(1);
    save("request-only-kind");
    confirm_tap();
    press_for(1400);
    expect_none("command the agent didn't write");
}

/* ------------------------------------------------------------------ questions */

static void question_scenes(void)
{
    open_first(STATE(ONE));
    save("question-rest");
    turn(1);
    save("question-choice");
    turn(2);
    confirm_tap();
    expect_sent("one answer", ANSWER("q1", "v1", "\"db\":\"SQLite\""));
    result(KNOB_RESULT_OK);
    run(300);
    save("outcome-answer-sent");

    open_first(STATE(MANY));
    save("multiple-rest");
    turn(-1);
    save("multiple-confirm-empty");
    clear_cues();
    confirm_tap();
    expect_none("confirming without choices");
    expect_cues("confirming without choices", "wall");
    turn(-3);
    confirm_tap();
    turn(-1);
    confirm_tap();
    turn(2);
    save("multiple-choice");
    confirm_tap();
    confirm_tap();
    expect_none("adding and removing the check marks");
    turn(2);
    save("multiple-confirm");
    confirm_tap();
    expect_sent("multiple choice", ANSWER("q2", "v1", "\"ci\":[\"Lint\",\"Unit tests\"]"));
    result(KNOB_RESULT_OK);

    open_first(STATE(MANY2));
    turn(1);
    confirm_tap();
    turn(-2);
    save("multiple-one-missing");
    confirm_tap();
    expect_none("fewer choices than the minimum");
    turn(2);
    turn(1);
    confirm_tap();
    turn(-3);
    confirm_tap();
    expect_sent("the minimum number of choices", ANSWER("q2", "v2", "\"ci\":[\"Lint\",\"Unit tests\"]"));
    result(KNOB_RESULT_OK);

    /* A single choice is still a list. */
    open_first(STATE(MANY));
    turn(4);
    confirm_tap();
    turn(1);
    confirm_tap();
    expect_sent("a single choice", ANSWER("q2", "v1", "\"ci\":[\"Type check\"]"));
    result(KNOB_RESULT_OK);
}

static void several_questions_scenes(void)
{
    open_first(STATE(THREE));
    save("three-questions-1");
    turn(1);
    confirm_tap();
    expect_view("second question, at rest", VIEW_REQUEST, 0);
    run(300);
    save("three-questions-2");
    /* From here a tap opens the Detail, and going back the question is still this one. */
    confirm_tap();
    expect_view("Detail from the second question", VIEW_DETAIL, 0);
    touch(150, 233, 300, 233, 150);
    turn(2);
    confirm_tap();
    turn(3);
    confirm_tap();
    turn(-1);
    confirm_tap();
    expect_none("three questions, before submitting");
    run(300);
    save("question-summary-first");
    confirm_tap();
    expect_none("a tap on the summary");
    touch(150, 233, 300, 233, 150);
    turn(1);
    save("question-summary");
    turn(-2);
    save("question-summary-start-over");
    /* Back by one question, and the answer is changed. */
    touch(150, 233, 300, 233, 150);
    expect_view("previous question", VIEW_REQUEST, 0);
    save("three-questions-3");
    turn(1);
    confirm_tap();
    turn(1);
    confirm_tap();
    expect_sent("three questions",
                ANSWER("q3", "v1", "\"db\":\"PostgreSQL\",\"ci\":[\"Unit tests\"],\"region\":\"Frankfurt\""));
    result(KNOB_RESULT_ERROR);
    expect_view("summary after an error", VIEW_REQUEST, 1);
    run(800);
    /* Starting over clears everything. */
    turn(-2);
    confirm_tap();
    expect_view("starting over", VIEW_REQUEST, 0);
    turn(2);
    confirm_tap();
    turn(-1);
    confirm_tap();
    expect_none("after starting over the choices are missing");

    /* The question changes halfway: it starts again from the first. */
    state(STATE(QUESTIONS("q3", DATABASE "," REGION, REV("v2"))));
    run(900);
    turn(2);
    confirm_tap();
    turn(1);
    confirm_tap();
    turn(1);
    confirm_tap();
    expect_sent("questions changed", ANSWER("q3", "v2", "\"db\":\"MySQL\",\"region\":\"Frankfurt\""));
    result(KNOB_RESULT_OK);

    /* The id of a question can be its text: it comes back whole, accents and quotation marks included. */
#define LONG_ID \
    "Why \\\"déjà vu\\\"? Which database do you prefer for the new notification service, given it will store " \
    "millions of rows, more reads than writes, and that the café à la crème in Cù Là Mì is on the old one?"
    open_first(STATE(QUESTIONS("q5", "{\"id\":\"" LONG_ID "\",\"header\":\"DB\",\"question\":\"" LONG_ID
                               "\",\"options\":[{\"label\":\"Olé\"},{\"label\":\"No\"}]}", REV("v1"))));
    turn(1);
    confirm_tap();
    expect_sent("long id with accents", ANSWER("q5", "v1", "\"" LONG_ID "\":\"Olé\""));
    result(KNOB_RESULT_OK);

    /* Several questions with incomplete text: only the submission is affected. */
    open_first(STATE(QUESTIONS("q4", DATABASE "," REGION, REV("v1") ",\"truncated\":true")));
    turn(1);
    confirm_tap();
    turn(1);
    confirm_tap();
    turn(1);
    confirm_tap();
    expect_none("questions with incomplete text: a tap is not enough");
    press_for(1300);
    expect_sent("questions with incomplete text",
                ANSWER("q4", "v1", "\"db\":\"PostgreSQL\",\"region\":\"Frankfurt\""));
    result(KNOB_RESULT_OK);
}

/* ------------------------------------------------------------------ read-only */

static void read_only_scenes(void)
{
    static const char *const STATES[] = {
        STATE(APPROVAL("n1", "command", "ls", ",\"readOnly\":true")),
        STATE(APPROVAL("n1", "command", "ls", REV("v1") ",\"readOnly\":true")),
        STATE(APPROVAL("n1", "command", "ls", "")),
        STATE_FROM("offline", SHORT),
        STATE(QUESTIONS("n2", CHECKS(""), ",\"readOnly\":true")),
        /* Two identical answers, a question without answers, two questions with the same id. */
        STATE(QUESTIONS("n3", "{\"id\":\"q\",\"header\":\"A\",\"question\":\"B?\",\"options\":[{\"label\":\"C\"},{\"label\":\"C\"}]}",
                        REV("v1"))),
        STATE(QUESTIONS("n4", DATABASE ",{\"id\":\"q\",\"header\":\"A\",\"question\":\"B?\",\"options\":[]}", REV("v1"))),
        STATE(QUESTIONS("n5", DATABASE "," DATABASE, REV("v1"))),
    };
    for (size_t i = 0; i < sizeof(STATES) / sizeof(STATES[0]); ++i) {
        open_first(STATES[i]);
        for (int option = 1; option <= 4; ++option) {
            turn(1);
            confirm_tap();
            press_for(1400);
            expect_none("read-only");
        }
    }
}

/* ------------------------------------------------------------------ random gestures */

/* Any state, with random revisions: the same request comes back sometimes unchanged and sometimes
 * changed. */
static void random_state(void)
{
    static const char *const STATES[] = {
        STATE(SHORT "," OTHER), STATE(SHORT2 "," LONG), STATE(OTHER "," THREE), STATE(LONG2 "," CUT "," MANY),
        STATE(CUT_FILE "," ONE), STATE(MANY2 "," SHORT), STATE(""), STATE_FROM("offline", SHORT "," ONE),
    };
    static const char MARK[] = "\"revision\":\"v";
    static char json[8192];
    snprintf(json, sizeof(json), "%s", STATES[rand() % 8]);
    for (char *at = json; (at = strstr(at, MARK)) != NULL; ++at) {
        at[sizeof(MARK) - 1] = (char)('0' + rand() % 3);
    }
    state(json);
}

static knob_result_t random_result(void)
{
    return rand() % 2 ? KNOB_RESULT_OK : (knob_result_t)(rand() % KNOB_RESULT_NONE);
}

/* What was really on the screen at rest, and for how long, before choosing. */
static struct {
    uint64_t print;
    int question;
    int ms;
} s_rested;

void sim_observe(void)
{
    const knob_waiting_t *item = g_ui.view == VIEW_REQUEST ? ui_find_request(g_ui.request, NULL) : NULL;
    if (item == NULL) {
        return;
    }
    const uint64_t print = knob_waiting_print(item);
    const int question = ui_question_index(item);
    if (s_rested.print != print || s_rested.question != question) {
        s_rested.print = print;
        s_rested.question = question;
        s_rested.ms = 0;
    }
    s_rested.ms += g_ui.focus == 0 ? 10 : 0;
}

/* The current contact. */
static struct {
    bool on;
    bool valid;  /* a single finger, sensed without interruption */
    int question;
    int ms;
    int left;    /* samples left before the release */
    int x;
    int y;
} s_finger;

static uint64_t s_sent_print;  /* fingerprint of the request of the last answer sent */
static uint64_t s_accepted;  /* fingerprint of the last accepted request, as long as it is in the state */
static bool s_random;

static void check_random_response(const knob_waiting_t *item)
{
    const ui_item_t target = ui_item_at(item, g_ui.focus);
    const bool hold = ui_needs_hold(item, &target);
    const uint64_t print = knob_waiting_print(item);
    if (!s_finger.valid || s_finger.question != ui_question_index(item)) {
        fail("random gestures", "a contact that doesn't count confirmed");
    } else if (hold ? !s_finger.on || s_finger.ms < 1190 : s_finger.on || s_finger.ms < 20 || s_finger.ms > 710) {
        fail("random gestures", "a contact of the wrong length confirmed");
    } else if (s_rested.print != print || s_rested.question != s_finger.question || s_rested.ms < 80) {
        fail("random gestures", "confirmed a text never shown at rest");
    } else if (item->read_only || item->revision[0] == '\0' || g_ui.link != UI_LINK_OK) {
        fail("random gestures", "answer sent while read-only or without a connection");
    } else if (print == s_accepted) {
        fail("random gestures", "second answer to a request already accepted");
    }
    s_finger.valid = false;  /* one contact, one answer */
}

void sim_check_response(const knob_response_t *response)
{
    if (response->stop_id != NULL) {
        if (s_random) {
            fail("random gestures", "stopped an agent when it couldn't be stopped");
        }
        return;
    }
    const knob_waiting_t *item = ui_find_request(g_ui.request, NULL);
    s_sent_print = item != NULL ? knob_waiting_print(item) : 0;
    if (item == NULL || g_ui.view != VIEW_REQUEST || s_shown.focus == 0 || s_shown.focus != g_ui.focus ||
        s_shown.request != g_ui.request || s_shown.print != s_sent_print ||
        strcmp(response->request_id, item->request_id) != 0) {
        fail("answer sent", "it is not the one that was on the screen when the finger touched it");
    } else if (s_random) {
        check_random_response(item);
    }
}

static void random_finger(void)
{
    static const int LENGTHS[] = { 1, 4, 8, 10, 12, 15, 60, 75, 125, 140, 160 };
    static int s_pause;
    if (s_finger.on && s_finger.left-- <= 0) {
        s_finger.on = false;
        (void)ui_touch(0, 0, 0);
        s_pause = rand() % 60;
    } else if (s_finger.on) {
        const int event = rand() % 600;
        if (event == 0) {
            s_finger.valid = false;
            (void)ui_touch(2, s_finger.x, s_finger.y);
        } else if (event == 1) {
            s_finger.valid = false;
            ui_touch_lost();
        } else {
            s_finger.ms += 10;
            (void)ui_touch(1, s_finger.x, s_finger.y);
        }
    } else if (s_pause-- <= 0) {
        const knob_waiting_t *item = g_ui.view == VIEW_REQUEST ? ui_find_request(g_ui.request, NULL) : NULL;
        if (item == NULL && rand() % 6 != 0) {
            /* The Detail and the Dial would stall the test: it often goes back to the request. */
            const bool back = g_ui.view == VIEW_DETAIL;
            if (back && rand() % 3 == 0) {
                ui_button(false);
                return;
            }
            touch(back ? 150 : 330, 233, back ? 300 : 200, 233, 150);
            return;
        }
        if (item != NULL && g_ui.focus == 0 && rand() % 3 != 0) {
            ui_knob(rand() % 2 ? 1 : -1);
            s_pause = 28;
            return;
        }
        s_finger.x = rand() % 5 ? BUTTON_X : rand() % 466;
        s_finger.y = rand() % 5 ? BUTTON_Y : rand() % 2 ? 325 : rand() % 466;
        s_finger.left = LENGTHS[rand() % 11];
        if (item != NULL && g_ui.focus > 0 && rand() % 3 != 0) {
            const ui_item_t target = ui_item_at(item, g_ui.focus);
            s_finger.left = ui_can_answer(item) && ui_needs_hold(item, &target) ? 130 : 10;
        }
        s_finger.on = s_finger.valid = true;
        s_finger.ms = 0;
        s_finger.question = item != NULL ? ui_question_index(item) : 0;
        finger_shown();
        (void)ui_touch(1, s_finger.x, s_finger.y);
    }
}

static void random_event(void)
{
    static bool s_linked = true;
    static const char *const IDS[] = { "a1", "a2", "a3", "q1", "q2" };
    const int event = rand() % 4000;
    if (event < 40) {
        ui_knob(event % 2 ? 1 : -1);
    } else if (event < 50) {
        random_state();
    } else if (event < 100 && g_ui.sending != 0) {
        const knob_result_t code = random_result();
        const knob_waiting_t *item = ui_find_request(g_ui.sending, NULL);
        const uint64_t print = item != NULL ? knob_waiting_print(item) : 0;
        ui_result(g_sent_id, code, "T3");
        s_accepted = code == KNOB_RESULT_OK && print == s_sent_print ? print : s_accepted;
    } else if (event < 103) {
        ui_result(g_sent_id - 1, random_result(), "T3");
    } else if (event < 108) {
        ui_button(false);
    } else if (event < 110) {
        ui_button(true);
    } else if (event < (s_linked ? 112 : 126)) {
        s_linked = !s_linked;
        ui_set_link(s_linked ? UI_LINK_OK : UI_LINK_BRIDGE, 0);
    } else if (event < 136) {
        const int k = rand() % 5;
        ui_alert(k < 3 ? KNOB_ALERT_APPROVAL : KNOB_ALERT_QUESTION, knob_id_hash(IDS[k]));
    } else if (event == 136) {
        ui_motion(MOTION_FACE_DOWN);
    } else if (event < 142) {
        ui_motion(event < 140 ? MOTION_FACE_UP : MOTION_BUMP);
    }
    /* If the accepted request changes or disappears, start again. */
    bool still = false;
    for (size_t i = 0; g_ui.state != NULL && i < g_ui.state->waiting_count; ++i) {
        still |= knob_waiting_print(&g_ui.state->waiting[i]) == s_accepted;
    }
    s_accepted = still ? s_accepted : 0;
}

/* A quarter of an hour of fingers, detents, button, states, outcomes and dropped connections in any
 * order, in 10 ms steps. Every answer sent goes through check_random_response(). */
static void random_scenes(void)
{
    const char *seed = getenv("KNOB_SIM_SEED");
    srand(seed != NULL ? (unsigned)atoi(seed) : 20261224);
    open_first(STATE(SHORT "," OTHER));
    s_random = true;
    for (int step = 0; step < 90000; ++step) {
        random_finger();
        random_event();
        run(10);
    }
    s_finger.on = false;
    (void)ui_touch(0, 0, 0);
    run(100);
    s_random = false;
    const int confirmed = g_sent_count - s_expected;
    s_expected = g_sent_count;
    if (confirmed < 25) {
        fail("random gestures", "too few confirmations for the test to mean anything");
    }
    printf("Random gestures: %d answers\n", confirmed);
    /* After all this the knob must still work. */
    ui_motion(MOTION_FACE_UP);
    ui_set_link(UI_LINK_OK, 0);
    run(7000);
    if (g_ui.dnd != DND_OFF) {
        ui_button(true);
    }
    open_first(STATE(SHORT));
    turn(1);
    confirm_tap();
    expect_sent("after the random gestures", RESPOND("a1", "v1", "accept"));
}

/* The texts of the answer must fit whole in their place, in every language. */
static void text_scenes(void)
{
    char offline[2][64];
    snprintf(offline[0], sizeof(offline[0]), TR(not_sent_offline), "T3");
    snprintf(offline[1], sizeof(offline[1]), TR(not_sent_offline), "Codex");
    const char *const toasts[] = {
        TR(not_sent), offline[0], offline[1], TR(not_confirmed), TR(changed), TR(read_only), TR(resolved),
        TR(already_done), TR(work_changed), TR(use_computer),
    };
    char check[64];
    snprintf(check, sizeof(check), TR(tap_to_check), 8);
    const char *const hints[] = {
        TR(turn_to_send), TR(tap_to_send), check, TR(tap_to_confirm), TR(hold_to_confirm), TR(keep_holding),
        TR(one_tap), TR(tap_to_retry), TR(tap_to_read), TR(approve_on_computer), TR(end_unlocks), TR(all_read),
        TR(tap_to_go_back),
    };
    for (size_t i = 0; i < sizeof(toasts) / sizeof(toasts[0]); ++i) {
        if (ui_text_width(&UI_MD22, toasts[i], 0) > TOAST_WIDTH) {
            fail("toast too long", toasts[i]);
        }
    }
    for (size_t i = 0; i < sizeof(hints) / sizeof(hints[0]); ++i) {
        if (ui_text_width(&UI_MD22, hints[i], 0) > (hints[i] == TR(end_unlocks) ? 250 : 264)) {
            fail("hint too long", hints[i]);
        }
    }
}

void answer_scenes(void)
{
    s_expected = g_sent_count;
    text_scenes();
    ui_button(false);
    approval_scenes();
    sending_scenes();
    failure_scenes();
    accident_scenes();
    hold_scenes();
    change_scenes();
    change_while_sending_scenes();
    late_result_scenes();
    dnd_scenes();
    reading_scenes();
    way_back_scenes();
    question_scenes();
    several_questions_scenes();
    read_only_scenes();
    random_scenes();
}
