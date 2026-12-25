#include "imu.h"

#include "driver/i2c_master.h"
#include "esp_check.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "knob_board.h"
#include "knob_input.h"

static const char *TAG = "imu";

/* Addresses, registers and values from Waveshare's 10_qmi8658 example. */
#define ADDRESS          0x6B
#define ADDRESS_ALT      0x6A
#define I2C_HZ           400000
#define I2C_TIMEOUT_MS   50
#define REG_WHO_AM_I     0x00
#define REG_CTRL1        0x02
#define REG_CTRL2        0x03
#define REG_CTRL7        0x08
#define REG_ACCEL        0x35
#define WHO_AM_I         0x05
#define CTRL1_AUTO_INCREMENT    0x40
#define CTRL2_250HZ_8G          0x23
#define CTRL7_ACCELEROMETER     0x01
#define LSB_PER_G        4096.0f

#define PERIOD_MS        40
#define RETRY_MS         5000
#define MAX_ERRORS       10

static i2c_master_dev_handle_t s_device;
static void (*s_on_event)(motion_event_t event);

static esp_err_t read_registers(uint8_t reg, uint8_t *data, size_t size)
{
    return i2c_master_transmit_receive(s_device, &reg, 1, data, size, I2C_TIMEOUT_MS);
}

static esp_err_t write_register(uint8_t reg, uint8_t value)
{
    const uint8_t data[] = { reg, value };
    return i2c_master_transmit(s_device, data, sizeof(data), I2C_TIMEOUT_MS);
}

static esp_err_t configure(void)
{
    uint8_t id = 0;
    ESP_RETURN_ON_ERROR(read_registers(REG_WHO_AM_I, &id, 1), TAG, "identity");
    ESP_RETURN_ON_FALSE(id == WHO_AM_I, ESP_ERR_INVALID_RESPONSE, TAG, "identity 0x%02X", id);
    ESP_RETURN_ON_ERROR(write_register(REG_CTRL1, CTRL1_AUTO_INCREMENT), TAG, "CTRL1");
    ESP_RETURN_ON_ERROR(write_register(REG_CTRL2, CTRL2_250HZ_8G), TAG, "CTRL2");
    return write_register(REG_CTRL7, CTRL7_ACCELEROMETER);
}

/* In the axes of the screen. The sensor is mounted rotated by half a turn around the vertical axis
 * of the screen: facing up it reads -1 g on z (measured by Waveshare, imu_service.c). */
static esp_err_t read_acceleration(float g[3])
{
    uint8_t raw[6];
    ESP_RETURN_ON_ERROR(read_registers(REG_ACCEL, raw, sizeof(raw)), TAG, "reading");
    for (int i = 0; i < 3; ++i) {
        const int16_t value = (int16_t)(raw[2 * i] | raw[2 * i + 1] << 8);
        g[i] = (float)value / LSB_PER_G * (i == 1 ? 1.0f : -1.0f);
    }
    return ESP_OK;
}

static void imu_task(void *arg)
{
    (void)arg;
    static const char *const NAMES[] = { "", "face down", "turned back over", "moved" };
    motion_t motion;
    motion_init(&motion);
    int errors = 0;
    TickType_t wake = xTaskGetTickCount();
    while (true) {
        float g[3];
        if (read_acceleration(g) == ESP_OK) {
            errors = 0;
            const motion_event_t event =
                motion_sample(&motion, g, esp_timer_get_time() / 1000, knob_haptic_is_active());
            if (event != MOTION_NONE) {
                ESP_LOGI(TAG, "%s (%.2f %.2f %.2f g)", NAMES[event], g[0], g[1], g[2]);
                s_on_event(event);
            }
        } else if (++errors >= MAX_ERRORS) {
            /* Better no gesture than an invented one: it retries without hurry. */
            errors = 0;
            vTaskDelay(pdMS_TO_TICKS(RETRY_MS));
            (void)configure();
            wake = xTaskGetTickCount();
        }
        vTaskDelayUntil(&wake, pdMS_TO_TICKS(PERIOD_MS));
    }
}

esp_err_t imu_start(void (*on_event)(motion_event_t event))
{
    s_on_event = on_event;
    i2c_master_bus_handle_t bus;
    ESP_RETURN_ON_ERROR(knob_board_i2c_init(&bus), TAG, "I2C bus");
    i2c_device_config_t config = {
        .dev_addr_length = I2C_ADDR_BIT_LEN_7,
        .device_address = i2c_master_probe(bus, ADDRESS, I2C_TIMEOUT_MS) == ESP_OK ? ADDRESS : ADDRESS_ALT,
        .scl_speed_hz = I2C_HZ,
    };
    ESP_RETURN_ON_ERROR(i2c_master_bus_add_device(bus, &config, &s_device), TAG, "device");
    ESP_RETURN_ON_ERROR(configure(), TAG, "configuration");
    return xTaskCreate(imu_task, "imu", 4096, NULL, 2, NULL) == pdPASS ? ESP_OK : ESP_ERR_NO_MEM;
}
