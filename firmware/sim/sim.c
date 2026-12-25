/*
 * The knob's screens on the computer. Each scene starts from a bridge state, simulates the inputs
 * with a fake clock and saves an image; some also check the cues that were played.
 *
 *   knob_sim <folder>            draws the screens and checks them
 *   knob_sim --link              driven by another program: see sim_link.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "alerts.h"
#include "cJSON.h"
#include "lvgl.h"
#include "sim.h"
#include "ui_private.h"
#include "ui_strings.h"

#define SIZE 466
/* Thursday, December 24, 2026, 16:42 UTC: 17:42 with an offset of one hour. */
#define NOW_UNIX 1798130520LL

static uint32_t s_ticks;
static uint16_t s_pixels[SIZE * SIZE];
static const char *s_folder;
char g_cues[256];
static int s_brightness;
static int s_failures;

static uint32_t tick_cb(void)
{
    return s_ticks;
}

static void flush_cb(lv_display_t *display, const lv_area_t *area, uint8_t *pixels)
{
    (void)area;
    (void)pixels;
    lv_display_flush_ready(display);
}

void alerts_play(cue_t cue, int level_percent)
{
    static const char *const NAMES[CUE_COUNT] = {
        "detent", "wall", "double", "approval", "question", "done", "error", "queued", "bridge-lost", "volume-test",
        "hold", "hold-done", "sent", "not-sent",
    };
    const size_t length = strlen(g_cues);
    snprintf(g_cues + length, sizeof(g_cues) - length, "%s%s%s", length ? " " : "", NAMES[cue],
             level_percent < 100 ? "-" : "");
}

static void set_brightness(int percent)
{
    s_brightness = percent;
}

static void set_volume(int percent)
{
    (void)percent;
}

static void save_settings(const ui_settings_t *settings)
{
    (void)settings;
}

int g_sent_count;
char *g_sent;
uint32_t g_sent_id;
bool g_refuse_send;

static bool respond(const knob_response_t *response)
{
    if (g_refuse_send) {
        return false;
    }
    cJSON_free(g_sent);
    g_sent = knob_response_to_json(response);
    if (g_sent == NULL) {
        fail("answer", "empty message");
        return false;
    }
    g_sent_id = response->id;
    ++g_sent_count;
    sim_check_response(response);
    return true;
}

void run(int ms)
{
    for (int elapsed = 0; elapsed < ms; elapsed += 10) {
        s_ticks += 10;
        lv_timer_handler();
        sim_observe();
    }
}

static void put32(uint8_t *out, uint32_t value)
{
    for (int i = 0; i < 4; ++i) {
        out[i] = (uint8_t)(value >> (8 * i));
    }
}

/* 24-bit BMP, with the circle of the screen cut out. */
void save(const char *name)
{
    char path[512];
    const uint32_t stride = (SIZE * 3 + 3) & ~3u;
    uint8_t header[54] = { 'B', 'M' };
    uint8_t row[SIZE * 3 + 4] = { 0 };
    snprintf(path, sizeof(path), "%s/%s.bmp", s_folder, name);
    FILE *file = fopen(path, "wb");
    if (file == NULL) {
        perror(path);
        exit(1);
    }
    put32(header + 2, 54 + stride * SIZE);
    put32(header + 10, 54);
    put32(header + 14, 40);
    put32(header + 18, SIZE);
    put32(header + 22, SIZE);
    header[26] = 1;
    header[28] = 24;
    fwrite(header, 1, sizeof(header), file);
    for (int y = SIZE - 1; y >= 0; --y) {
        for (int x = 0; x < SIZE; ++x) {
            const int dx = x - 233;
            const int dy = y - 233;
            const uint16_t pixel = dx * dx + dy * dy <= 233 * 233 ? s_pixels[y * SIZE + x] : 0x2104;
            row[x * 3] = (uint8_t)((pixel & 0x1F) << 3);
            row[x * 3 + 1] = (uint8_t)((pixel >> 5 & 0x3F) << 2);
            row[x * 3 + 2] = (uint8_t)((pixel >> 11) << 3);
        }
        fwrite(row, 1, stride, file);
    }
    fclose(file);
}

void state(const char *json)
{
    cJSON *root = cJSON_Parse(json);
    knob_state_t *parsed = root != NULL ? knob_state_from_json(root, strlen(json)) : NULL;
    if (parsed == NULL) {
        fprintf(stderr, "invalid test state\n");
        exit(1);
    }
    cJSON_Delete(root);
    ui_set_state(parsed);
}

void touch(int x, int y, int to_x, int to_y, int ms)
{
    for (int elapsed = 0; elapsed < ms; elapsed += 10) {
        (void)ui_touch(1, x + (to_x - x) * elapsed / ms, y + (to_y - y) * elapsed / ms);
        run(10);
    }
    (void)ui_touch(1, to_x, to_y);
    (void)ui_touch(0, 0, 0);
    run(200);
}

void tap(int x, int y)
{
    touch(x, y, x, y, 100);
}

void expect_cues(const char *what, const char *expected)
{
    if (strcmp(g_cues, expected) != 0) {
        printf("ERROR %s: cues \"%s\", expected \"%s\"\n", what, g_cues, expected);
        ++s_failures;
    }
    g_cues[0] = '\0';
}

void fail(const char *what, const char *detail)
{
    printf("ERROR %s: %s\n", what, detail);
    ++s_failures;
}

/* Compares two images already saved. */
void expect_same(const char *what, const char *first, const char *second, bool same)
{
    const char *names[] = { first, second };
    uint64_t prints[2] = { 0 };
    for (int i = 0; i < 2; ++i) {
        char path[512];
        snprintf(path, sizeof(path), "%s/%s.bmp", s_folder, names[i]);
        FILE *file = fopen(path, "rb");
        for (int byte = 0; file != NULL && (byte = fgetc(file)) != EOF;) {
            prints[i] = (prints[i] ^ (uint64_t)byte) * 0x100000001b3ULL + 1;
        }
        if (file != NULL) {
            fclose(file);
        }
    }
    if ((prints[0] == prints[1]) != same) {
        printf("ERROR %s: the screens %s\n", what, same ? "are different" : "are the same");
        ++s_failures;
    }
}

void expect_brightness(const char *what, int expected)
{
    if (s_brightness != expected) {
        printf("ERROR %s: brightness %d, expected %d\n", what, s_brightness, expected);
        ++s_failures;
    }
}

/* The standard options arrive without a label: the interface adds it, in its own language. */
#define OPTIONS \
    "\"options\":[{\"decision\":\"accept\"},{\"decision\":\"acceptForSession\"}," \
    "{\"label\":\"Always allow pnpm\",\"decision\":\"acceptAlways\",\"warning\":\"Applies to every similar command\"}," \
    "{\"decision\":\"decline\"}]"
#define THREAD(id, project, title, provider, status, extra) \
    "{\"id\":\"" id "\",\"project\":\"" project "\",\"title\":\"" title "\",\"provider\":\"" provider \
    "\",\"status\":\"" status "\"" extra "}"
#define STORE(status)    THREAD("t1", "petstore", "Fix login", "claude", status, "")
#define WEBAPP(status) THREAD("t2", "webapp", "Build image", "codex", status, "")
#define DONE \
    THREAD("t3", "calendar", "Recurring reminders in the calendar", "claude", "done", \
           ",\"unread\":true,\"durationMs\":720000,\"lastMessage\":\"I added weekly recurrence and the tests.\"")
#define RUNNING \
    THREAD("t4", "webapp", "Move the mobile backend to Go", "codex", "running", \
           ",\"since\":\"2026-12-24T16:30:00Z\"")
#define RUNNING2 THREAD("t5", "site", "Where's Mì Café à la crème?", "opencode", "running", "")
/* Done and already seen in T3: it is still open, but it has nothing to say. */
#define IDLE \
    THREAD("t6", "petstore", "macOS version installed", "claude", "done", \
           ",\"since\":\"2026-12-24T16:24:00Z\",\"durationMs\":147000,\"lastMessage\":\"You are on macOS 27.3.\"")
#define IDLE2 THREAD("t7", "calendar", "Notes", "codex", "idle", "")
#define FAILED THREAD("t8", "site", "Docs", "opencode", "error", ",\"statusDetail\":\"Usage limit reached\"")
/* The agent doesn't say what it is asking: only the type is left. */
#define NO_TEXT \
    "{\"type\":\"approval\",\"requestId\":\"r5\",\"threadId\":\"t1\",\"kind\":\"command\",\"summary\":\"\"," \
    OPTIONS ",\"createdAt\":\"2026-12-24T16:40:00Z\",\"readOnly\":true}"
#define NO_QUESTIONS \
    "{\"type\":\"question\",\"requestId\":\"r6\",\"threadId\":\"t1\",\"questions\":[]," \
    "\"createdAt\":\"2026-12-24T16:40:00Z\",\"readOnly\":true}"
#define SHORT_COMMAND \
    "{\"type\":\"approval\",\"requestId\":\"r1\",\"threadId\":\"t1\",\"kind\":\"command\"," \
    "\"summary\":\"pnpm test --filter api -- --runInBand\",\"detail\":\"pnpm test --filter api -- --runInBand\"," \
    OPTIONS ",\"createdAt\":\"2026-12-24T16:40:00Z\",\"readOnly\":true}"
#define LONG_COMMAND \
    "{\"type\":\"approval\",\"requestId\":\"r2\",\"threadId\":\"t2\",\"kind\":\"command\"," \
    "\"summary\":\"docker run --rm -v \\\"$PWD\\\":/app\"," \
    "\"detail\":\"docker run --rm -v \\\"$PWD\\\":/app -w /app node:24 sh -c \\\"npm ci && npm run build && npm test -- " \
    "--coverage --reporters=default --reporters=jest-junit --outputFile=reports/junit.xml && node scripts/publish-" \
    "coverage.mjs\\\"\\nrm -rf <U+202E>tmp\",\"reason\":\"Checks the image before publishing it.\"," \
    OPTIONS ",\"createdAt\":\"2026-12-24T16:41:30Z\",\"readOnly\":true}"
#define FILE_CHANGE \
    "{\"type\":\"approval\",\"requestId\":\"r3\",\"threadId\":\"t2\",\"kind\":\"file-change\"," \
    "\"summary\":\"~/projects/webapp/services/backend/internal/identity/handler.go\"," \
    OPTIONS ",\"createdAt\":\"2026-12-24T16:41:30Z\",\"readOnly\":true}"
#define QUESTION \
    "{\"type\":\"question\",\"requestId\":\"r4\",\"threadId\":\"t2\",\"questions\":[{\"id\":\"q\"," \
    "\"header\":\"Database\",\"question\":\"Which database should the new notification service use?\"," \
    "\"options\":[{\"label\":\"PostgreSQL\",\"description\":\"Same as today: no data migration\"}," \
    "{\"label\":\"MySQL\"},{\"label\":\"SQLite\",\"description\":\"A single file\"}]}]," \
    "\"createdAt\":\"2026-12-24T16:41:30Z\",\"readOnly\":true}"
#define STATE(source, threads, waiting) \
    "{\"type\":\"state\",\"source\":\"" source "\",\"threads\":[" threads "],\"waiting\":[" waiting "]}"

static void idle_agent_scenes(void)
{
    state(STATE("online", IDLE, ""));
    run(300);
    save("idle-dial");
    ui_knob(1);
    run(400);
    save("idle-selection");
    tap(233, 233);
    save("idle-thread");
    ui_button(false);
    state(STATE("online", FAILED "," DONE "," RUNNING "," IDLE "," IDLE2, ""));
    run(300);
    save("mixed-counts");
    state(STATE("online", RUNNING "," IDLE "," IDLE2, ""));
    run(300);
    save("idle-and-working");
    state(STATE("online", STORE("waiting"), NO_TEXT));
    run(300);
    touch(330, 233, 200, 233, 150);
    save("request-no-text");
    ui_button(false);
    state(STATE("online", STORE("waiting"), NO_QUESTIONS));
    run(300);
    touch(330, 233, 200, 233, 150);
    save("question-no-text");
    g_cues[0] = '\0';
    ui_knob(1);
    run(300);
    expect_cues("no option to browse", "wall");
    tap(233, 233);
    save("question-no-text-detail");
    ui_button(false);
    g_cues[0] = '\0';
}

static void dial_scenes(void)
{
    state(STATE("online", DONE "," RUNNING "," RUNNING2, ""));
    run(500);
    save("dial-quiet");

    state(STATE("online", STORE("waiting") "," WEBAPP("waiting") "," DONE "," RUNNING "," RUNNING2,
                SHORT_COMMAND "," LONG_COMMAND));
    run(4850);
    save("dial-waiting");
    for (int i = 0; i < 4; ++i) {
        ui_knob(1);
        run(200);
    }
    save("dial-selection");
    expect_cues("browsing the agents", "detent detent detent detent");
    ui_knob(-1);
    run(300);
    tap(233, 233);
    save("thread-done");
    tap(233, 373);
    run(100);
    save("after-seen");
    g_cues[0] = '\0';
}

static void request_scenes(void)
{
    ui_button(false);
    ui_button(false);
    run(100);
    touch(330, 233, 200, 233, 150);
    save("read-only-request");
    ui_knob(1);
    run(400);
    save("choice-read-only");
    ui_knob(1);
    ui_knob(1);
    run(400);
    save("read-only-choice-warning");
    g_cues[0] = '\0';
    tap(233, 233);
    expect_cues("a read-only tap doesn't confirm", "wall");
    run(12100);
    save("choice-expired");

    touch(330, 233, 200, 233, 150);
    save("read-only-request-long");
    tap(233, 373);
    run(200);
    save("read-only-detail-start");
    for (int i = 0; i < 4; ++i) {
        ui_knob(1);
        run(300);
    }
    save("read-only-detail");
    for (int i = 0; i < 12; ++i) {
        ui_knob(1);
        run(300);
    }
    save("read-only-detail-end");
    g_cues[0] = '\0';
    ui_knob(1);
    expect_cues("end of the text", "wall");
    touch(150, 233, 300, 233, 150);

    state(STATE("online", STORE("waiting") "," WEBAPP("waiting"), SHORT_COMMAND "," FILE_CHANGE));
    run(100);
    save("read-only-already-answered");
    expect_cues("request answered elsewhere", "double");
    run(2500);
    touch(330, 233, 200, 233, 150);
    save("read-only-file-edit");

    state(STATE("online", STORE("waiting") "," WEBAPP("waiting"), SHORT_COMMAND "," FILE_CHANGE "," QUESTION));
    ui_alert(KNOB_ALERT_QUESTION, knob_id_hash("r4"));
    run(400);
    save("queued");
    expect_cues("queued request", "queued");
    run(3000);
    touch(330, 233, 200, 233, 150);
    save("read-only-question");
    ui_knob(1);
    run(400);
    save("read-only-question-choice");
    g_cues[0] = '\0';
}

static void settings_scenes(void)
{
    ui_button(false);
    ui_button(false);
    run(300);
    save("settings");
    tap(233, 233);
    ui_knob(1);
    run(300);
    save("volume");
    expect_cues("adjusting the volume", "volume-test detent");
    ui_button(false);
    for (int i = 0; i < 6; ++i) {
        ui_knob(1);
        run(300);
    }
    tap(233, 233);
    save("about");
    /* A tap anywhere goes back to Settings, on the same item. */
    tap(233, 373);
    save("about-exit");
    tap(233, 233);
    save("about-again");
    expect_same("a tap leaves About and you can go back in", "about", "about-again", true);
    expect_same("a tap leaves About", "about", "about-exit", false);
    ui_button(false);
    ui_button(true);
    run(200);
    save("do-not-disturb");
    g_cues[0] = '\0';
    ui_alert(KNOB_ALERT_APPROVAL, knob_id_hash("r1"));
    run(500);
    expect_cues("alert with Do not disturb", "");
    ui_button(true);
    run(500);
    expect_cues("end of Do not disturb", "queued");

    /* While adjusting, the notice of a request isn't drawn: a tap there confirms, and opens nothing. */
    state(STATE("online", STORE("waiting"), SHORT_COMMAND));
    ui_button(false);
    run(200);
    tap(233, 233);
    ui_alert(KNOB_ALERT_APPROVAL, knob_id_hash("r1"));
    run(200);
    if (g_ui.view != VIEW_ADJUST || g_ui.toast_until == 0) {
        fail("adjusting", "the request isn't announced");
    }
    tap(233, 86);
    if (g_ui.view != VIEW_SETTINGS) {
        fail("adjusting", "the tap didn't confirm the value");
    }
    ui_button(false);
    run(3000);
}

static void idle_scenes(void)
{
    state(STATE("online", STORE("waiting") "," WEBAPP("waiting") "," DONE "," RUNNING "," RUNNING2, SHORT_COMMAND));
    run(21000);
    save("always-on-waiting");
    expect_brightness("dimmed screen", 10);
    ui_alert(KNOB_ALERT_APPROVAL, knob_id_hash("r1"));
    run(300);
    save("request-alert");
    expect_cues("new approval", "approval");
    expect_brightness("an alert turns the screen on", 80);
    run(20500);
    expect_brightness("dims again", 10);
    touch(233, 233, 233, 233, 100);
    expect_brightness("the first tap turns it on", 80);
    save("after-first-tap");
    /* Never seen: reminders 3 and 8 minutes after it arrived. */
    run(9 * 60 * 1000);
    expect_cues("reminders", "approval- approval-");
    state(STATE("online", RUNNING "," RUNNING2, ""));
    run(30000);
    save("always-on-quiet");
    state(STATE("online", "", ""));
    run(11 * 60 * 1000);
    expect_brightness("with no agents the screen turns off", 0);
    state(STATE("online", IDLE "," IDLE2, ""));
    run(11 * 60 * 1000);
    expect_brightness("with only idle agents the screen turns off", 0);
    state(STATE("online", RUNNING, ""));
    run(200);
    expect_brightness("a new agent turns it back on", 10);
    g_cues[0] = '\0';
}

static void link_scenes(void)
{
    state(STATE("online", STORE("waiting") "," WEBAPP("waiting") "," DONE "," RUNNING "," RUNNING2,
                SHORT_COMMAND "," LONG_COMMAND));
    ui_set_link(UI_LINK_BRIDGE, 8000);
    ui_knob(1);
    run(4000);
    save("short-drop");
    run(2000);
    ui_set_link(UI_LINK_BRIDGE, 8000);
    run(100);
    save("bridge-unreachable");
    ui_set_link(UI_LINK_WIFI, 4000);
    run(100);
    save("no-wifi");
    ui_set_link(UI_LINK_BAD_KEY, 0);
    run(100);
    save("key-rejected");
    g_cues[0] = '\0';
    run(30000);
    expect_cues("bridge lost for 30 seconds", "bridge-lost");
    ui_set_link(UI_LINK_OK, 0);
    state(STATE("offline", STORE("waiting") "," WEBAPP("waiting") "," DONE "," RUNNING "," RUNNING2,
                SHORT_COMMAND "," LONG_COMMAND));
    ui_knob(1);
    run(6500);
    save("not-responding-with-agents");
    state(STATE("unpaired", "", ""));
    run(200);
    save("bridge-to-pair");
    state(STATE("demo", "", ""));
    run(200);
    save("no-agents");
}

int main(int argc, char **argv)
{
    static const ui_platform_t PLATFORM = { set_brightness, set_volume, save_settings, respond };
    static const ui_settings_t SETTINGS = UI_SETTINGS_DEFAULT;
    s_folder = argc > 1 ? argv[1] : ".";
    if (strcmp(s_folder, "--link") != 0) {
        mkdir(s_folder, 0755);  /* if it is already there, fine */
    }
    for (int language = 0; language < UI_LANGUAGE_COUNT; ++language) {
        const int wrong = ui_strings_check((ui_language_t)language);
        if (wrong > 0) {
            printf("ERROR language %d: %d texts missing or with different placeholders\n", language, wrong);
            ++s_failures;
        }
    }

    lv_init();
    lv_tick_set_cb(tick_cb);
    lv_display_t *display = lv_display_create(SIZE, SIZE);
    lv_display_set_flush_cb(display, flush_cb);
    lv_display_set_buffers(display, s_pixels, NULL, sizeof(s_pixels), LV_DISPLAY_RENDER_MODE_DIRECT);

    ui_create(display, &PLATFORM, &SETTINGS);
    ui_info_t info = { .firmware = "1.0.0", .ssid = "Home-2G", .address = "192.168.1.40" };
    ui_set_info(&info);
    ui_set_link(UI_LINK_WIFI, 0);
    run(500);
    if (strcmp(s_folder, "--link") != 0) {
        save("startup");
    }
    ui_set_link(UI_LINK_BRIDGE, 0);
    snprintf(info.bridge, sizeof(info.bridge), "MacBook-Pro");
    ui_set_info(&info);
    ui_set_link(UI_LINK_OK, 0);
    ui_set_clock(NOW_UNIX, 60);
    ui_knob(1);  /* an input, so that the dimming doesn't start right away */
    g_cues[0] = '\0';

    if (strcmp(s_folder, "--link") == 0) {
        link_session();
        return s_failures != 0;
    }
    idle_agent_scenes();
    dial_scenes();
    request_scenes();
    settings_scenes();
    idle_scenes();
    link_scenes();
    quiet_scenes();
    motion_scenes();
    stop_scenes();
    source_scenes();
    answer_scenes();
    printf(s_failures == 0 ? "Screens saved, checks passed\n" : "%d checks failed\n", s_failures);
    return s_failures != 0;
}
