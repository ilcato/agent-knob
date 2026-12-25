/*
 * Settings saved on the board (NVS): Wi-Fi, address and key of the bridge.
 * They are written over the serial port with tools/provision.py: they don't go through the
 * repository or the firmware binary.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"
#include "ui/ui.h"

typedef struct {
    char ssid[33];
    char password[65];
    char host[64];
    uint16_t port;
    char key[33];  /* TLS-PSK key: mbedTLS accepts at most 32 bytes */
} app_config_t;

/* Initializes NVS and reads the settings. *configured is false if any is missing. */
esp_err_t app_config_load(app_config_t *config, bool *configured);

/* Listens on the serial port for the commands of tools/provision.py. After saving, the board
 * restarts with the new settings. */
esp_err_t app_config_start_provisioning(void);

/* Interface preferences: they stay at their defaults if they have never been saved. */
void app_config_load_ui(ui_settings_t *settings);
esp_err_t app_config_save_ui(const ui_settings_t *settings);
