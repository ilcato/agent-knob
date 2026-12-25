/* The simulator's tools, shared by the scenes. */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "ui.h"

/* The answers sent: how many, the text of the last one and its number, needed for the outcome. */
extern int g_sent_count;
extern char *g_sent;
extern uint32_t g_sent_id;
/* As if no bridge were connected. */
extern bool g_refuse_send;

/* Lets time pass, in 10 ms steps. */
void run(int ms);
/* Saves the screen to a file with this name. */
void save(const char *name);
/* A "state" message from the bridge. */
void state(const char *json);
/* A contact that goes from one point to another in ms milliseconds, then 200 ms of waiting. */
void touch(int x, int y, int to_x, int to_y, int ms);
void tap(int x, int y);
/* The cues played since the last check. */
extern char g_cues[256];
void expect_cues(const char *what, const char *expected);
void fail(const char *what, const char *detail);

void expect_brightness(const char *what, int expected);
/* Compares two images already saved. */
void expect_same(const char *what, const char *first, const char *second, bool same);

/* A finger that rests on the screen, stays still and lifts. Every answer that is sent is compared with
 * what was on the screen when the finger touched it. */
void finger_down(int x, int y);
void finger_stays(int x, int y, int ms);
void finger_up(void);

/* sim_link.c: the interface driven by another program, for e2e/. */
void link_session(void);

/* sim_quiet.c: Quiet hours. */
void quiet_scenes(void);

/* sim_motion.c: the gestures made with the board. */
void motion_scenes(void);

/* sim_stop.c: stopping an agent. */
void stop_scenes(void);

/* sim_sources.c: the agents of other programs, read-only, and programs that don't respond. */
void source_scenes(void);

/* sim_answers.c: the answers. */
void answer_scenes(void);
/* Called every 10 ms: keeps track of what has stayed on the screen. */
void sim_observe(void);
/* Called for every answer sent: checks that it is the one that was on the screen. */
void sim_check_response(const knob_response_t *response);
