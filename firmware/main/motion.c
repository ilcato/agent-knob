#include "motion.h"

#include <math.h>
#include <string.h>

/* The thresholds, all here: those of docs/ui-design.md, section 7, tested on the board. There z
 * reads about 0.13 more: upside down on a flat surface it is -0.88, and resting on the cable even
 * less. */
#define FACE_DOWN_G      (-0.7f)  /* z below this value: face down… */
#define FACE_DOWN_MS     1500     /* …if it stays there for this long */
#define FACE_UP_G        (-0.5f)  /* z above this value: it no longer is */
#define FACE_UP_MS       200
#define BUMP_G           0.15f    /* distance from the rest position */
#define BUMP_GAP_MS      1000     /* a single gesture produces many samples above the threshold */
#define MOTOR_SETTLE_MS  300      /* after the vibration the board still swings */
#define START_MS         1000     /* the time to learn the rest position */
#define REST_TIME_MS     1000.0f  /* how long the rest position takes to follow the real one */
/* Outside these limits it is not gravity: the sensor is faulty or the board is falling. */
#define MIN_G            0.3f
#define MAX_GAP_MS       1000

void motion_init(motion_t *motion)
{
    memset(motion, 0, sizeof(*motion));
    motion->turning_since = -1;
}

static void start(motion_t *motion, const float g[3], int64_t now_ms)
{
    memcpy(motion->rest, g, sizeof(motion->rest));
    motion->deaf_until = now_ms + START_MS;
    motion->turning_since = -1;
    motion->started = true;
}

static motion_event_t follow_face(motion_t *motion, float z, int64_t now_ms)
{
    const bool turning = motion->face_down ? z > FACE_UP_G : z < FACE_DOWN_G;
    if (!turning) {
        motion->turning_since = -1;
        return MOTION_NONE;
    }
    if (motion->turning_since < 0) {
        motion->turning_since = now_ms;
    }
    if (now_ms - motion->turning_since < (motion->face_down ? FACE_UP_MS : FACE_DOWN_MS)) {
        return MOTION_NONE;
    }
    motion->turning_since = -1;
    motion->face_down = !motion->face_down;
    return motion->face_down ? MOTION_FACE_DOWN : MOTION_FACE_UP;
}

motion_event_t motion_sample(motion_t *motion, const float g[3], int64_t now_ms, bool motor_running)
{
    const float size = sqrtf(g[0] * g[0] + g[1] * g[1] + g[2] * g[2]);
    if (!(size >= MIN_G)) {  /* also if it is not a number */
        return MOTION_NONE;
    }
    const int64_t elapsed = now_ms - motion->last_sample;
    if (!motion->started || elapsed > MAX_GAP_MS) {
        start(motion, g, now_ms);
    }
    motion->last_sample = now_ms;

    const motion_event_t face = follow_face(motion, g[2], now_ms);
    if (motor_running) {
        motion->deaf_until = now_ms + MOTOR_SETTLE_MS;
    }
    if (now_ms < motion->deaf_until) {
        /* As long as nudges are not listened to, the rest position is the current one. */
        memcpy(motion->rest, g, sizeof(motion->rest));
        return face;
    }
    float distance = 0;
    const float weight = fminf((float)elapsed / REST_TIME_MS, 1.0f);
    for (int i = 0; i < 3; ++i) {
        const float change = g[i] - motion->rest[i];
        distance += change * change;
        motion->rest[i] += change * weight;
    }
    if (face == MOTION_NONE && sqrtf(distance) > BUMP_G) {
        motion->deaf_until = now_ms + BUMP_GAP_MS;
        return MOTION_BUMP;
    }
    return face;
}
