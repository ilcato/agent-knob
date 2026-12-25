/* The quiet periods that start and end by themselves. */
#include <stdio.h>
#include "sim.h"
#include "ui_private.h"

/* Friday, December 25, 2026, midnight UTC. */
#define MIDNIGHT_UTC 1798156800LL

#define THREADS \
    "{\"id\":\"t1\",\"project\":\"petstore\",\"title\":\"Fix login\",\"provider\":\"claude\",\"status\":\"waiting\"}"
#define APPROVAL(id) \
    "{\"type\":\"approval\",\"requestId\":\"" id "\",\"threadId\":\"t1\",\"kind\":\"command\",\"summary\":\"ls\"," \
    "\"options\":[{\"decision\":\"accept\"},{\"decision\":\"decline\"}],\"createdAt\":\"2026-12-24T16:40:00Z\"," \
    "\"revision\":\"v1\"}"
#define STATE(waiting) \
    "{\"type\":\"state\",\"source\":\"online\",\"threads\":[" THREADS "],\"waiting\":[" waiting "]}"

/* The local time where the knob is, with one hour ahead of UTC. */
static void set_clock(int hour, int minute, int second)
{
    ui_set_clock(MIDNIGHT_UTC + ((hour - 1) * 60 + minute) * 60 + second, 60);
}

static void minutes(int count)
{
    run(count * 60 * 1000);
}

/* A change has just happened: ten minutes must pass before another one. */
static void settle(void)
{
    minutes(11);
}

static void expect_night(const char *what, bool night)
{
    if (g_ui.night != night) {
        fail(what, night ? "the quiet period hasn't started" : "it is in the quiet period");
    }
}

static void expect_view_is(const char *what, ui_view_t view)
{
    if (g_ui.view != view) {
        fail(what, "it is not the right screen");
    }
}

static void to_dial(void)
{
    while (g_ui.view != VIEW_DIAL) {
        ui_button(false);
        run(100);
    }
}

/* An item in Settings, brought to value with the detents and confirmed with a tap. */
static void set_setting(ui_setting_t setting, int value)
{
    to_dial();
    ui_button(false);
    run(100);
    while (g_ui.setting != setting) {
        ui_knob(1);
        run(300);
    }
    tap(233, 233);
    while (g_ui.adjust != value) {
        ui_knob(g_ui.adjust < value ? 1 : -1);
        run(20);
    }
    run(300);
    tap(233, 233);
    to_dial();
}

static void night_scenes(void)
{
    ui_set_link(UI_LINK_OK, 0);
    to_dial();
    state(STATE(""));
    set_clock(21, 40, 0);
    run(1000);
    g_cues[0] = '\0';
    minutes(30);
    expect_night("Quiet hours are off by default", false);

    set_clock(21, 40, 0);
    set_setting(SETTING_NIGHT, 1);
    ui_button(false);
    run(300);
    while (g_ui.setting != SETTING_NIGHT_FROM) {
        ui_knob(1);
        run(300);
        if (g_ui.setting == SETTING_NIGHT) {
            save("quiet-hours-item");
        }
    }
    tap(233, 233);
    save("quiet-hours-from");
    ui_button(false);
    to_dial();
    if (!g_ui.settings.night || g_ui.settings.night_from != 44 || g_ui.settings.night_to != 14) {
        fail("Quiet hours", "the time range is not 22:00-07:00");
    }

    set_clock(21, 58, 0);
    run(25000);
    expect_night("before 22:00", false);
    expect_brightness("before 22:00 the screen is dimmed", 10);
    minutes(2);
    expect_night("from 22:00", true);
    expect_brightness("from 22:00 the screen is off", 0);

    /* A clock correction around 22:00 doesn't end the quiet period. */
    g_cues[0] = '\0';
    set_clock(21, 59, 57);
    run(1000);
    expect_night("clock corrected by a few seconds", true);

    /* A request, at night: no sounds, no screen. */
    state(STATE(APPROVAL("n1")));
    ui_alert(KNOB_ALERT_APPROVAL, knob_id_hash("n1"));
    minutes(20);
    expect_cues("a request at night", "");
    expect_brightness("a request at night", 0);

    /* It can still be used: the first tap turns it on. */
    tap(233, 233);
    expect_brightness("a tap at night", 80);
    save("quiet-hours");
    ui_knob(1);
    run(300);
    expect_cues("detents can be felt at night too", "detent");
    run(25000);
    expect_brightness("then it turns off again", 0);

    /* Midnight. */
    set_clock(23, 58, 0);
    minutes(5);
    expect_night("after midnight", true);
    expect_brightness("after midnight", 0);

    /* The end: a single alert, with the request on the screen. */
    set_clock(6, 58, 0);
    run(1000);
    expect_night("before 7:00", true);
    g_cues[0] = '\0';
    minutes(2);
    run(1000);
    expect_night("from 7:00", false);
    expect_cues("at 7:00 with someone waiting", "approval");
    expect_view_is("at 7:00 with someone waiting", VIEW_REQUEST);
    save("quiet-hours-end");
    set_clock(6, 59, 58);
    minutes(1);
    expect_cues("clock corrected around 7:00", "");

    /* With no one waiting it ends silently. */
    state(STATE(""));
    settle();
    set_clock(22, 30, 0);
    settle();
    expect_night("the following night", true);
    set_clock(6, 59, 0);
    run(1000);
    g_cues[0] = '\0';
    minutes(2);
    expect_night("the following morning", false);
    expect_cues("at 7:00 with no one waiting", "");
    expect_brightness("at 7:00 the screen goes back to dimmed", 10);
}

/* Daylight saving time: the bridge sends the new offset, the local time jumps and the time range follows it. */
static void daylight_saving_scenes(void)
{
    /* March 28, 2027, 05:30 UTC: 6:30 in standard time, 7:30 in daylight saving time. */
    const int64_t spring = 1806211800LL;
    settle();
    ui_set_clock(spring, 60);
    run(1000);
    expect_night("6:30 in standard time", true);
    settle();
    ui_set_clock(spring + 11 * 60, 120);
    run(1000);
    expect_night("7:41 in daylight saving time", false);
    /* October 31, 2027, 05:30 UTC: 7:30 in daylight saving time, 6:30 in standard time. */
    const int64_t autumn = 1824960600LL;
    settle();
    ui_set_clock(autumn, 120);
    run(1000);
    expect_night("7:30 in daylight saving time", false);
    ui_set_clock(autumn, 60);
    run(1000);
    expect_night("6:30 in standard time", true);
}

static void overlapping_scenes(void)
{
    /* If Do not disturb is on too, the end of Quiet hours doesn't sound: the last one to end decides. */
    state(STATE(APPROVAL("n2")));
    set_clock(6, 59, 0);
    run(1000);
    ui_button(true);
    settle();
    set_clock(7, 1, 0);
    g_cues[0] = '\0';
    minutes(1);
    expect_night("end with Do not disturb", false);
    expect_cues("end with Do not disturb", "");
    ui_button(true);
    run(500);
    expect_cues("then Do not disturb ends too", "queued");  /* the knob is in use */

    /* A time range without midnight in the middle, and an empty one. */
    settle();
    set_setting(SETTING_NIGHT_FROM, 26);
    set_setting(SETTING_NIGHT_TO, 28);
    set_clock(12, 59, 0);
    run(100);
    expect_night("before 13:00", false);
    minutes(2);
    expect_night("from 13:00 to 14:00", true);
    set_setting(SETTING_NIGHT, 0);
    run(200);
    expect_night("turning it off in Settings applies right away", false);
    set_setting(SETTING_NIGHT_TO, 26);
    set_setting(SETTING_NIGHT, 1);
    minutes(1);
    expect_night("same start and end: no quiet period", false);
    set_setting(SETTING_NIGHT, 0);
}

void quiet_scenes(void)
{
    night_scenes();
    daylight_saving_scenes();
    overlapping_scenes();
}
