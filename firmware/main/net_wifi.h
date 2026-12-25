/*
 * Wi-Fi in station mode through the ESP32 coprocessor, with automatic reconnection.
 */
#pragma once

#include <stdint.h>
#include "esp_err.h"

/* Called from the event task at every change: address is the IP address obtained, or
 * NULL if the connection is missing; in that case it retries in retry_ms. */
typedef void (*net_wifi_cb_t)(const char *address, uint32_t retry_ms);

/* Requires NVS initialized (app_config_load) and knob_board_prepare(). */
esp_err_t net_wifi_start(const char *ssid, const char *password, net_wifi_cb_t callback);
