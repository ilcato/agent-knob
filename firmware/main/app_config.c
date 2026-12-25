#include "app_config.h"

#include <stdio.h>
#include <string.h>
#include "cJSON.h"
#include "driver/uart.h"
#include "esp_app_desc.h"
#include "esp_check.h"
#include "esp_log.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs.h"
#include "nvs_flash.h"

static const char *TAG = "app_config";

#define NVS_NAMESPACE "agentknob"
#define CONSOLE_UART  CONFIG_ESP_CONSOLE_UART_NUM
#define LINE_MAX_LEN  512
/* Prefix of the messages exchanged with tools/provision.py, in the middle of the logs. */
#define PREFIX        "@agentknob "

static esp_err_t read_string(nvs_handle_t nvs, const char *name, char *out, size_t size)
{
    return nvs_get_str(nvs, name, out, &size);
}

/* Missing entries stay empty. */
static void read_config(app_config_t *config)
{
    memset(config, 0, sizeof(*config));
    nvs_handle_t nvs;
    if (nvs_open(NVS_NAMESPACE, NVS_READONLY, &nvs) != ESP_OK) {
        return;
    }
    (void)read_string(nvs, "ssid", config->ssid, sizeof(config->ssid));
    (void)read_string(nvs, "password", config->password, sizeof(config->password));
    (void)read_string(nvs, "host", config->host, sizeof(config->host));
    (void)nvs_get_u16(nvs, "port", &config->port);
    (void)read_string(nvs, "psk", config->key, sizeof(config->key));
    nvs_close(nvs);
}

static bool is_complete(const app_config_t *config)
{
    return config->ssid[0] != '\0' && config->host[0] != '\0' && config->port != 0 && config->key[0] != '\0';
}

static esp_err_t save(const app_config_t *config)
{
    nvs_handle_t nvs;
    ESP_RETURN_ON_ERROR(nvs_open(NVS_NAMESPACE, NVS_READWRITE, &nvs), TAG, "opening NVS");
    esp_err_t ret = nvs_set_str(nvs, "ssid", config->ssid);
    if (ret == ESP_OK) {
        ret = nvs_set_str(nvs, "password", config->password);
    }
    if (ret == ESP_OK) {
        ret = nvs_set_str(nvs, "host", config->host);
    }
    if (ret == ESP_OK) {
        ret = nvs_set_u16(nvs, "port", config->port);
    }
    if (ret == ESP_OK) {
        ret = nvs_set_str(nvs, "psk", config->key);
    }
    if (ret == ESP_OK) {
        ret = nvs_commit(nvs);
    }
    nvs_close(nvs);
    return ret;
}

/* Separate bytes instead of a structure: adding an entry doesn't make the others unreadable. */
void app_config_load_ui(ui_settings_t *settings)
{
    *settings = (ui_settings_t)UI_SETTINGS_DEFAULT;
    nvs_handle_t nvs;
    if (nvs_open(NVS_NAMESPACE, NVS_READONLY, &nvs) != ESP_OK) {
        return;
    }
    uint8_t value;
    if (nvs_get_u8(nvs, "volume", &value) == ESP_OK && value <= 5) {
        settings->volume = value;
    }
    if (nvs_get_u8(nvs, "brightness", &value) == ESP_OK && value >= 1 && value <= 5) {
        settings->brightness = value;
    }
    if (nvs_get_u8(nvs, "always_on", &value) == ESP_OK) {
        settings->always_on = value != 0;
    }
    if (nvs_get_u8(nvs, "night", &value) == ESP_OK) {
        settings->night = value != 0;
    }
    if (nvs_get_u8(nvs, "night_from", &value) == ESP_OK && value < 48) {
        settings->night_from = value;
    }
    if (nvs_get_u8(nvs, "night_to", &value) == ESP_OK && value < 48) {
        settings->night_to = value;
    }
    nvs_close(nvs);
}

esp_err_t app_config_save_ui(const ui_settings_t *settings)
{
    nvs_handle_t nvs;
    ESP_RETURN_ON_ERROR(nvs_open(NVS_NAMESPACE, NVS_READWRITE, &nvs), TAG, "opening NVS");
    esp_err_t ret = nvs_set_u8(nvs, "volume", settings->volume);
    if (ret == ESP_OK) {
        ret = nvs_set_u8(nvs, "brightness", settings->brightness);
    }
    if (ret == ESP_OK) {
        ret = nvs_set_u8(nvs, "always_on", settings->always_on);
    }
    if (ret == ESP_OK) {
        ret = nvs_set_u8(nvs, "night", settings->night);
    }
    if (ret == ESP_OK) {
        ret = nvs_set_u8(nvs, "night_from", settings->night_from);
    }
    if (ret == ESP_OK) {
        ret = nvs_set_u8(nvs, "night_to", settings->night_to);
    }
    if (ret == ESP_OK) {
        ret = nvs_commit(nvs);
    }
    nvs_close(nvs);
    return ret;
}

esp_err_t app_config_load(app_config_t *config, bool *configured)
{
    *configured = false;
    esp_err_t ret = nvs_flash_init();
    if (ret == ESP_ERR_NVS_NO_FREE_PAGES || ret == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_RETURN_ON_ERROR(nvs_flash_erase(), TAG, "erasing NVS");
        ret = nvs_flash_init();
    }
    ESP_RETURN_ON_ERROR(ret, TAG, "starting NVS");

    read_config(config);
    *configured = is_complete(config);
    return ESP_OK;
}

/* If the field is missing, the saved value stays. */
static bool copy_field(const cJSON *root, const char *name, char *out, size_t size)
{
    const cJSON *field = cJSON_GetObjectItemCaseSensitive(root, name);
    if (field == NULL) {
        return true;
    }
    const char *value = cJSON_GetStringValue(field);
    return value != NULL && strlcpy(out, value, size) < size;
}

static bool copy_port(const cJSON *root, uint16_t *out)
{
    const cJSON *port = cJSON_GetObjectItemCaseSensitive(root, "port");
    if (port == NULL) {
        return true;
    }
    if (!cJSON_IsNumber(port) || port->valueint <= 0 || port->valueint > UINT16_MAX) {
        return false;
    }
    *out = (uint16_t)port->valueint;
    return true;
}

/* Applies the fields present to the configuration. At the end nothing must be missing. */
static bool parse(const char *json, app_config_t *config)
{
    cJSON *root = cJSON_Parse(json);
    const bool ok = cJSON_IsObject(root) &&
                    copy_field(root, "ssid", config->ssid, sizeof(config->ssid)) &&
                    copy_field(root, "password", config->password, sizeof(config->password)) &&
                    copy_field(root, "host", config->host, sizeof(config->host)) &&
                    copy_port(root, &config->port) &&
                    copy_field(root, "psk", config->key, sizeof(config->key)) && is_complete(config);
    cJSON_Delete(root);
    return ok;
}

/* The line may contain the password and the key: it must never be written to the logs. */
static void handle_line(const char *line)
{
    if (strncmp(line, PREFIX, strlen(PREFIX)) != 0) {
        return;
    }
    line += strlen(PREFIX);
    /* Not on the stack, which a crash prints on the serial port. */
    static app_config_t config;
    read_config(&config);
    if (strcmp(line, "?") == 0) {
        printf(PREFIX "ready %s %s\n", esp_app_get_description()->version,
               is_complete(&config) ? "configured" : "empty");
        return;
    }
    if (!parse(line, &config)) {
        printf(PREFIX "error bad format\n");
        return;
    }
    esp_err_t ret = save(&config);
    if (ret != ESP_OK) {
        printf(PREFIX "error %s\n", esp_err_to_name(ret));
        return;
    }
    printf(PREFIX "ok\n");
    fflush(stdout);
    vTaskDelay(pdMS_TO_TICKS(200));
    esp_restart();
}

static void provisioning_task(void *arg)
{
    (void)arg;
    static char line[LINE_MAX_LEN];
    size_t length = 0;
    bool overflow = false;
    while (true) {
        uint8_t byte;
        if (uart_read_bytes(CONSOLE_UART, &byte, 1, portMAX_DELAY) != 1) {
            continue;
        }
        if (byte == '\r' || byte == '\n') {
            line[length] = '\0';
            if (!overflow && length > 0) {
                handle_line(line);
            }
            memset(line, 0, sizeof(line));
            length = 0;
            overflow = false;
        } else if (length < sizeof(line) - 1) {
            line[length++] = (char)byte;
        } else {
            overflow = true;
        }
    }
}

esp_err_t app_config_start_provisioning(void)
{
    ESP_RETURN_ON_ERROR(uart_driver_install(CONSOLE_UART, 1024, 0, 0, NULL, 0), TAG, "UART driver");
    ESP_RETURN_ON_FALSE(xTaskCreate(provisioning_task, "provisioning", 4096, NULL, 2, NULL) == pdPASS,
                        ESP_ERR_NO_MEM, TAG, "task");
    return ESP_OK;
}
