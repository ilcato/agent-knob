/*
 * Reads the QMI8658 accelerometer on the shared I2C bus. motion.c recognizes the gestures.
 */
#pragma once

#include "esp_err.h"
#include "motion.h"

/* Starts the reading. on_event is called from the IMU task: it must only forward to a queue. */
esp_err_t imu_start(void (*on_event)(motion_event_t event));
