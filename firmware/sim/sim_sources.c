/* Agents of other programs next to those of T3 Code: you can read them, but nothing is sent from here. The
 * two programs are made up: for the first the bridge knows what an agent is asking, for the second only that
 * it is waiting. */
#include <stdio.h>
#include <string.h>
#include "sim.h"
#include "ui_private.h"
#include "ui_text.h"

#define T3_REQUEST \
    "{\"type\":\"approval\",\"requestId\":\"r1\",\"threadId\":\"t1\",\"kind\":\"command\",\"summary\":\"pnpm test\"," \
    "\"detail\":\"pnpm test\",\"options\":[{\"decision\":\"accept\"},{\"decision\":\"decline\"}]," \
    "\"createdAt\":\"2026-12-24T16:39:00Z\",\"revision\":\"a\"}"
#define READ_ONLY_REQUEST \
    "{\"type\":\"approval\",\"requestId\":\"r9\",\"threadId\":\"t1\",\"kind\":\"command\",\"summary\":\"pnpm test\"," \
    "\"detail\":\"pnpm test\",\"options\":[{\"decision\":\"accept\"},{\"decision\":\"decline\"}]," \
    "\"createdAt\":\"2026-12-24T16:39:00Z\",\"readOnly\":true}"
#define OTHER_REQUEST(id, thread, type, body) \
    "{\"type\":\"" type "\",\"requestId\":\"other:" id "\",\"threadId\":\"other:" thread "\"," body \
    ",\"createdAt\":\"2026-12-24T16:40:00.000Z\",\"readOnly\":true"
#define PERMISSION \
    OTHER_REQUEST("t1:1:a", "t1", "approval", \
        "\"kind\":\"permission\",\"summary\":\"approve Bash: touch /tmp/check.txt\"," \
        "\"detail\":\"approve Bash: touch /tmp/check.txt\",\"options\":[]") "}"
#define LONG_PERMISSION \
    OTHER_REQUEST("t1:2:b", "t1", "approval", \
        "\"kind\":\"permission\",\"summary\":\"approve Bash: docker run --rm -v /Users/a/grocery:/app\"," \
        "\"detail\":\"approve Bash: docker run --rm -v /Users/a/grocery:/app -w /app node:24 sh -c 'npm ci && npm " \
        "run build && npm test -- --coverage --reporters=default --outputFile=reports/junit.xml'\",\"options\":[]") "}"
#define NO_TEXT \
    OTHER_REQUEST("t2:1:a", "t2", "approval", "\"kind\":\"permission\",\"summary\":\"\",\"options\":[]") "}"
#define ASK \
    OTHER_REQUEST("t3:1:a", "t3", "question", \
        "\"questions\":[{\"id\":\"q1\",\"header\":\"Notification service\"," \
        "\"question\":\"answer: Which database? (PostgreSQL · SQLite)\",\"options\":[]}]") "}"
#define THREAD(id, project, title, provider, status, extra) \
    "{\"id\":\"" id "\",\"project\":\"" project "\",\"title\":\"" title "\",\"provider\":\"" provider \
    "\",\"status\":\"" status "\",\"since\":\"2026-12-24T16:30:00Z\"" extra "}"
#define OTHER(id, project, title, provider, status) \
    THREAD("other:" id, project, title, provider, status, ",\"origin\":\"Other\"")
#define T3_THREAD     THREAD("t1", "petstore", "Fix login", "claude", "waiting", ",\"origin\":\"T3\"")
#define TUI(id, project, title, provider, status) \
    THREAD("other-tui:" id, project, title, provider, status, ",\"origin\":\"Other TUI\"")
/* The longest case: a name that doesn't fit. */
#define TUI_THREADS \
    "{\"id\":\"other-tui:a\",\"project\":\"photo-app\",\"title\":\"Count Docker containers\",\"provider\":\"codex\"," \
    "\"status\":\"waiting\",\"origin\":\"Other TUI\"}," \
    TUI("b", "backup", "Nightly backup", "antigravity-experimental", "running")
/* The second one doesn't say what the agent is asking, nor since when. */
#define TUI_REQUEST \
    "{\"type\":\"approval\",\"requestId\":\"other-tui:a:7\",\"threadId\":\"other-tui:a\",\"kind\":\"unknown\"," \
    "\"summary\":\"\",\"options\":[],\"readOnly\":true}"
/* A permission whose text is missing. */
#define CODEX THREAD("other:t9", "photo-app", "Count Docker containers", "codex", "waiting", ",\"origin\":\"Other\"")
#define CODEX_REQUEST OTHER_REQUEST("t9:1", "t9", "approval", "\"kind\":\"permission\",\"summary\":\"\",\"options\":[]") "}"
#define OTHER_THREADS \
    OTHER("t1", "grocery", "Fix the prices", "claude", "waiting") "," \
    OTHER("t2", "site", "t2", "codex", "waiting") "," \
    OTHER("t3", "webapp", "Notification service", "claude", "waiting") "," \
    OTHER("vps/t4", "backup", "Nightly backup", "claude", "running")
/* If only one program responds, the bridge doesn't say where its agents come from. */
#define ONLY_OTHER THREAD("other:t1", "grocery", "Fix the prices", "claude", "waiting", "")
#define STATE(threads, waiting) \
    "{\"type\":\"state\",\"source\":\"online\",\"threads\":[" threads "],\"waiting\":[" waiting "]}"

static void to_dial(void)
{
    while (g_ui.view != VIEW_DIAL) {
        ui_button(false);
        run(100);
    }
    run(300);
}

/* Tries all the gestures that would send an answer. */
static void expect_read_only(const char *what, uint64_t request)
{
    const int sent = g_sent_count;
    if (g_ui.view != VIEW_REQUEST || g_ui.request != request) {
        fail(what, "the request is not on the screen");
        return;
    }
    run(1000);
    g_cues[0] = '\0';
    ui_knob(1);
    run(400);
    expect_cues(what, "wall");
    finger_down(233, 233);
    finger_stays(233, 233, 1500);
    finger_up();
    to_dial();
    if (g_sent_count != sent) {
        fail(what, "an answer was sent");
    }
}

/* The selection on the Dial, which shows the agent, the program and since when. */
static void select_first(const char *json, const char *name)
{
    to_dial();
    state(json);
    run(300);
    ui_knob(1);
    run(300);
    save(name);
}

/* The texts that contain the name of a program must fit with every one of them. */
static void name_scenes(void)
{
    static const char *const NAMES[] = { "T3 Code", "Codex", "Claude Code" };
    static const char *const ORIGINS[] = { "T3", "Codex", "Claude Code" };
    static const char *const AGENTS[] = { "Claude", "Codex", "Opencode", "Cursor", "Copilot", "Gemini" };
    char text[128], minutes[24];
    for (int i = 0; i < 3; ++i) {
        const char *const titles[] = { TR(source_title), TR(unpaired_title) };
        for (int k = 0; k < 2; ++k) {
            snprintf(text, sizeof(text), titles[k], NAMES[i]);
            if (ui_text_width(&UI_SB32, text, 0) > 380) {
                fail("title too long", text);
            }
        }
        snprintf(text, sizeof(text), TR(source_detail), NAMES[i]);
        if (ui_text_width(&UI_MD22, text, 0) > 380) {
            fail("explanation too long", text);
        }
        snprintf(text, sizeof(text), TR(answer_in), ORIGINS[i]);
        if (ui_text_width(&UI_MD22, text, 0) + 28 > 330) {
            fail("line too long", text);
        }
        snprintf(minutes, sizeof(minutes), TR(minutes_ago), 59);
        /* Only T3 runs several agents: for the others the program already says which it is. */
        for (size_t k = 0; k < (i == 0 ? sizeof(AGENTS) / sizeof(AGENTS[0]) : 1); ++k) {
            snprintf(text, sizeof(text), "%s%s%s  ·  %s", i == 0 ? AGENTS[k] : "", i == 0 ? "  ·  " : "", ORIGINS[i],
                     minutes);
            if (ui_text_width(&UI_MD22, text, 0) > 330) {
                fail("agent's line too long", text);
            }
        }
    }
}

/* The bridge says which program doesn't respond: there are no names in the firmware. */
static void absence_scenes(void)
{
#define ABSENT(source, name) \
    "{\"type\":\"state\",\"source\":\"" source "\"" name ",\"threads\":[" T3_THREAD "],\"waiting\":[]}"
    static const struct {
        const char *json;
        const char *name;
    } CASES[] = {
        { ABSENT("offline", ",\"sourceName\":\"T3 Code\""), "not-responding" },
        { ABSENT("offline", ",\"sourceName\":\"Other\""), "not-responding-other" },
        { ABSENT("offline", ",\"sourceName\":\"Other TUI\""), "not-responding-other-tui" },
        { ABSENT("offline", ""), "not-responding-no-name" },
        { ABSENT("unpaired", ",\"sourceName\":\"T3 Code\""), "to-connect-t3" },
        { ABSENT("unpaired", ""), "to-connect" },
    };
    for (size_t i = 0; i < sizeof(CASES) / sizeof(CASES[0]); ++i) {
        to_dial();
        state(CASES[i].json);
        run(300);
        save(CASES[i].name);
    }
    to_dial();
}

/* If the bridge restarts, or a program is closed or gets disconnected, the request disappears together with its
 * thread: it hasn't been answered, and the knob must not say it has. */
static void vanished_scenes(void)
{
    static const struct {
        const char *json;
        bool resolved;
    } CASES[] = {
        { "{\"type\":\"state\",\"source\":\"offline\",\"sourceName\":\"T3 Code\",\"threads\":[],\"waiting\":[]}", false },
        { "{\"type\":\"state\",\"source\":\"unpaired\",\"threads\":[],\"waiting\":[]}", false },
        { STATE(OTHER_THREADS, PERMISSION), false },
        { STATE(THREAD("t1", "petstore", "Fix login", "claude", "running", ""), ""), true },
    };
    for (size_t i = 0; i < 2 * sizeof(CASES) / sizeof(CASES[0]); ++i) {
        const bool resolved = CASES[i / 2].resolved;
        const bool answering = i % 2 != 0;
        to_dial();
        state(STATE(T3_THREAD, T3_REQUEST));
        run(300);
        touch(330, 233, 200, 233, 150);
        run(1000);
        if (answering) {  /* the confirmation was sent, the outcome doesn't arrive */
            ui_knob(1);
            run(500);
            finger_down(233, 233);
            finger_stays(233, 233, 80);
            finger_up();
            if (g_ui.sending == 0) {
                fail("request gone", "the answer was not sent");
            }
        }
        g_cues[0] = '\0';
        state(CASES[i / 2].json);
        run(answering && resolved ? 1500 : 100);
        if ((g_ui.view == VIEW_RESOLVED) != resolved) {
            fail("request gone", resolved ? "doesn't say it has been answered" : "takes it as already answered");
        }
        if (!answering) {
            expect_cues("request gone", resolved ? "double" : "");
        } else if (!resolved) {
            /* It may have been sent: nothing else is known. */
            run(5000);
            if (g_ui.view != VIEW_DIAL || g_ui.toast_until == 0 || strcmp(g_ui.toast_text, TR(not_confirmed)) != 0) {
                fail("request gone while sending", "doesn't say the confirmation is missing");
            }
        }
        run(4000);
    }
    g_cues[0] = '\0';
}

static void open_request(const char *json, const char *name, const char *id)
{
    to_dial();
    state(json);
    run(300);
    touch(330, 233, 200, 233, 150);
    save(name);
    expect_read_only(name, knob_id_hash(id));
}

void source_scenes(void)
{
    ui_set_link(UI_LINK_OK, 0);
    to_dial();
    state(STATE(T3_THREAD "," OTHER_THREADS, T3_REQUEST "," PERMISSION "," NO_TEXT "," ASK));
    run(300);
    save("other-dial");
    for (int i = 0; i < 2; ++i) {
        ui_knob(1);
        run(200);
    }
    save("other-selection");
    to_dial();

    open_request(STATE(OTHER_THREADS, PERMISSION), "other-permission", "other:t1:1:a");
    touch(330, 233, 200, 233, 150);
    touch(233, 300, 233, 150, 150);
    save("other-permission-detail");
    open_request(STATE(OTHER_THREADS, LONG_PERMISSION), "other-permission-long", "other:t1:2:b");
    open_request(STATE(ONLY_OTHER, PERMISSION), "other-alone", "other:t1:1:a");
    open_request(STATE(OTHER_THREADS, NO_TEXT), "other-permission-no-text", "other:t2:1:a");
    open_request(STATE(OTHER_THREADS, ASK), "other-question", "other:t3:1:a");

    open_request(STATE(CODEX "," T3_THREAD, CODEX_REQUEST), "codex-permission-no-text", "other:t9:1");
    select_first(STATE(CODEX "," T3_THREAD, CODEX_REQUEST), "codex-selection");

    open_request(STATE(TUI_THREADS "," T3_THREAD, TUI_REQUEST), "other-tui-request", "other-tui:a:7");
    select_first(STATE(TUI_THREADS "," T3_THREAD, TUI_REQUEST), "other-tui-selection");
    ui_knob(1);
    run(300);
    save("other-tui-selection-long");
    to_dial();
    name_scenes();

    /* A read-only request with options: the program is not written over the next option. */
    state(STATE(T3_THREAD, READ_ONLY_REQUEST));
    run(300);
    tap(233, 233);
    save("read-only-with-origin");
    to_dial();
    state(STATE(THREAD("t1", "petstore", "Fix login", "claude", "waiting", ""), READ_ONLY_REQUEST));
    run(300);
    tap(233, 233);
    save("read-only-without-origin");
    expect_same("the origin and the next option", "read-only-with-origin", "read-only-without-origin", true);
    to_dial();

    /* A sign-in is done only on the computer: the agent waits, but there is no request to open. */
    state(STATE(OTHER_THREADS, ""));
    run(300);
    ui_knob(1);
    run(400);
    tap(233, 233);
    save("other-sign-in");
    if (g_ui.view != VIEW_DIAL || g_ui.toast_until == 0) {
        fail("other-sign-in", "doesn't say to answer on the computer");
    }
    run(3100);
    /* Working, but without the button to stop it. */
    ui_knob(-1);
    run(400);
    tap(233, 233);
    save("other-thread");
    const knob_thread_t *thread = ui_open_thread();
    if (g_ui.view != VIEW_THREAD || thread == NULL || ui_can_stop(thread)) {
        fail("other-thread", "it could be stopped");
    }
    tap(233, 373);
    if (g_ui.view != VIEW_THREAD) {
        fail("other-thread", "a tap where there is no button marked it as seen");
    }
    to_dial();
    absence_scenes();
    vanished_scenes();
    to_dial();
    g_cues[0] = '\0';
}
