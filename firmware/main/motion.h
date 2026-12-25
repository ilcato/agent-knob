/*
 * Recognizes the gestures from the accelerometer's values: board face down, lifted or nudged.
 * It doesn't depend on the board: imu.c passes it the real readings, the simulator the fake ones.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef enum {
    MOTION_NONE,
    MOTION_FACE_DOWN,  /* laid down with the screen toward the table */
    MOTION_FACE_UP,    /* turned back over */
    MOTION_BUMP,       /* lifted or nudged */
} motion_event_t;

typedef struct {
    bool started;
    bool face_down;
    int64_t turning_since;  /* since when the position has been the opposite one; -1 if it isn't */
    float rest[3];          /* slow average: the acceleration when nobody is touching it */
    int64_t last_sample;
    int64_t deaf_until;     /* until when nudges don't count */
} motion_t;

void motion_init(motion_t *motion);

/* A reading, in g, in the axes of the screen: x to the right, y up, z out of the glass (at rest
 * on the table it is +1). motor_running: the vibration is on, and shakes the board. */
motion_event_t motion_sample(motion_t *motion, const float g[3], int64_t now_ms, bool motor_running);
