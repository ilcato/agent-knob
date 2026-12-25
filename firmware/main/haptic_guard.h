/*
 * Protection of the system timer while the vibration motor is spinning.
 *
 * On this board the motor disturbs the SYSTIMER, which every now and then jumps back by seconds:
 * the FreeRTOS tick stops and after 800 ms the watchdog restarts the board. As long as the
 * protection is active, another timer checks the counters every 500 µs and repairs the ones that
 * have gone back.
 *
 * The three functions must be called from core 0 (app_main and the esp_timer task): the elapsed
 * time is measured with the cycle counter, which is different for each core.
 */
#pragma once

#include "esp_err.h"

esp_err_t haptic_guard_init(void);
/* Before turning on the motor; does nothing if the protection is already active. */
void haptic_guard_start(void);
/* When the motor has finished spinning by inertia, as soon as it is turned off. */
void haptic_guard_stop(void);
