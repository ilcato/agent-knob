/* The gestures made with the board: first the recognition, with fake readings, then the interface. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "motion.h"
#include "sim.h"
#include "ui_private.h"

#define PERIOD_MS 40

static motion_t s_motion;
static int64_t s_time;
static int s_events[4];
static float s_noise;  /* amplitude of the noise from the sensor and the table */
static bool s_motor;

/* The board stays in one position for ms, with a shake that alternates on every sample. */
static void hold(float x, float y, float z, float shake, int ms)
{
    for (int elapsed = 0; elapsed < ms; elapsed += PERIOD_MS) {
        const float sign = elapsed / PERIOD_MS % 2 ? -1.0f : 1.0f;
        const float noise = s_noise * ((float)(rand() % 2001) / 1000.0f - 1.0f);
        const float g[3] = { x + shake * sign + noise, y + noise, z + shake * sign - noise };
        s_time += PERIOD_MS;
        ++s_events[motion_sample(&s_motion, g, s_time, s_motor)];
    }
}

static void expect_events(const char *what, int face_down, int face_up, int bumps)
{
    if (s_events[MOTION_FACE_DOWN] != face_down || s_events[MOTION_FACE_UP] != face_up ||
        (bumps < 0 ? s_events[MOTION_BUMP] == 0 : s_events[MOTION_BUMP] != bumps)) {
        char text[96];
        snprintf(text, sizeof(text), "%d face down, %d face up, %d bumps", s_events[MOTION_FACE_DOWN],
                 s_events[MOTION_FACE_UP], s_events[MOTION_BUMP]);
        fail(what, text);
    }
    memset(s_events, 0, sizeof(s_events));
}

static void recognition(void)
{
    srand(1);
    motion_init(&s_motion);
    s_time = 5000;
    s_noise = 0.02f;
    hold(0, 0, 1, 0, 60000);
    expect_events("still on the table", 0, 0, 0);
    hold(0, 0, 1, 0.05f, 10000);
    expect_events("someone is typing on the keyboard", 0, 0, 0);
    hold(0, 0, 1, 0.3f, PERIOD_MS);
    hold(0, 0, 1, 0, 3000);
    expect_events("a bump", 0, 0, 1);
    hold(0.1f, 0.1f, 1.2f, 0, 200);
    hold(0.3f, 0.2f, 0.9f, 0, 400);
    hold(0, 0, 1, 0, 5000);
    expect_events("lifted and put back down", 0, 0, -1);

    /* The vibration shakes the board more than a bump does, and goes on for a while afterwards. */
    for (int i = 0; i < 20; ++i) {
        s_motor = true;
        hold(0, 0, 1, 0.5f, 400);
        s_motor = false;
        hold(0, 0, 1, 0.3f, 200);
        hold(0, 0, 1, 0, 2000);
    }
    expect_events("the vibration is not a bump", 0, 0, 0);

    hold(0, 0.7f, -0.7f, 0, 300);
    hold(0, 0, -1, 0, 1000);
    hold(0, 0, 1, 0, 3000);
    expect_events("turned over for one second", 0, 0, -1);
    hold(0, 0, -1, 0, 10000);
    expect_events("face down", 1, 0, -1);
    hold(0, 0, -1, 0.05f, 10000);
    expect_events("still, face down", 0, 0, 0);
    /* Near the threshold it must not oscillate. */
    hold(0, 0.6f, -0.79f, 0, 5000);
    hold(0, 0.7f, -0.7f, 0, 5000);
    s_events[MOTION_BUMP] = 0;
    expect_events("tilted, face down", 0, 0, 0);
    hold(0, 0, 1, 0, 3000);
    expect_events("turned back up", 0, 1, -1);
    hold(0, 0.95f, 0.3f, 0, 5000);
    s_events[MOTION_BUMP] = 0;
    expect_events("standing upright is not face down", 0, 0, 0);

    /* The board's real values, tilted because the cable is underneath. */
    hold(0.16f, 0.02f, 1.13f, 0, 3000);
    memset(s_events, 0, sizeof(s_events));
    hold(0.45f, 0.1f, -0.75f, 0, 5000);
    hold(0.16f, 0.02f, 1.13f, 0, 3000);
    s_events[MOTION_BUMP] = 0;
    expect_events("turned over on the cable", 1, 1, 0);

    /* Impossible readings: faulty sensor or board in free fall. */
    hold(0, 0, 1, 0, 3000);
    memset(s_events, 0, sizeof(s_events));
    s_noise = 0;
    hold(0, 0, 0, 0, 5000);
    hold(NAN, 0, -1, 0, 5000);
    hold(0, 0, 1, 0, 3000);
    expect_events("impossible readings", 0, 0, 0);
    /* After an interruption the position is learned from scratch. */
    s_time += 60000;
    hold(0.5f, 0, 0.86f, 0, 3000);
    expect_events("after an interruption", 0, 0, 0);
}

#define THREADS \
    "{\"id\":\"t1\",\"project\":\"petstore\",\"title\":\"Fix login\",\"provider\":\"claude\",\"status\":\"waiting\"}"
#define STATE(waiting) \
    "{\"type\":\"state\",\"source\":\"online\",\"threads\":[" THREADS "],\"waiting\":[" waiting "]}"
#define APPROVAL \
    "{\"type\":\"approval\",\"requestId\":\"m1\",\"threadId\":\"t1\",\"kind\":\"command\",\"summary\":\"ls\"," \
    "\"options\":[{\"decision\":\"accept\"},{\"decision\":\"decline\"}],\"createdAt\":\"2026-12-24T16:40:00Z\"," \
    "\"revision\":\"v1\"}"

static void interface(void)
{
    ui_set_link(UI_LINK_OK, 0);
    state(STATE(""));
    run(30000);
    expect_brightness("at rest", 10);
    ui_motion(MOTION_BUMP);
    run(100);
    expect_brightness("lifted", 80);
    run(11000);
    expect_brightness("then it dims", 10);

    /* Face down: screen off, no alerts, and taps and detents don't count. */
    ui_motion(MOTION_FACE_DOWN);
    run(100);
    expect_brightness("face down", 0);
    g_cues[0] = '\0';
    state(STATE(APPROVAL));
    ui_alert(KNOB_ALERT_APPROVAL, knob_id_hash("m1"));
    run(60000);
    ui_motion(MOTION_BUMP);
    tap(233, 233);
    ui_knob(1);
    run(500);
    expect_cues("face down", "");
    expect_brightness("face down with a request", 0);
    ui_motion(MOTION_FACE_UP);
    run(500);
    expect_cues("turned back up with someone waiting", "approval");
    expect_brightness("turned back up", 80);
    if (g_ui.view != VIEW_REQUEST || g_ui.focus != 0) {
        fail("turned back up", "doesn't show the request at rest");
    }

    /* Turned over while choosing: the choice is canceled, even halfway through a press. */
    const int sent = g_sent_count;
    run(800);
    ui_knob(1);
    run(300);
    (void)ui_touch(1, 233, 233);
    run(50);
    ui_motion(MOTION_FACE_DOWN);
    (void)ui_touch(1, 233, 233);
    run(50);
    (void)ui_touch(0, 0, 0);
    run(300);
    ui_motion(MOTION_FACE_UP);
    run(1000);
    if (g_sent_count != sent || g_ui.focus != 0) {
        fail("turned over while choosing", "the choice is still there");
    }

    /* Do not disturb chosen earlier stays on even after it is turned back up. */
    ui_button(true);
    run(100);
    ui_motion(MOTION_FACE_DOWN);
    run(1000);
    g_cues[0] = '\0';
    ui_motion(MOTION_FACE_UP);
    run(500);
    expect_cues("turned back up with Do not disturb", "");
    if (g_ui.dnd == DND_OFF) {
        fail("turned back up", "turned off Do not disturb");
    }
    ui_button(true);
    run(500);
    g_cues[0] = '\0';
    ui_button(false);
}

void motion_scenes(void)
{
    recognition();
    interface();
}
