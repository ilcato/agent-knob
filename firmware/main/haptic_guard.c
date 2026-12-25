/*
 * SPDX-FileCopyrightText: 2026 Waveshare
 * SPDX-License-Identifier: Apache-2.0
 *
 * Adapted from Waveshare's examples/factory/components/app_services/haptic_service.c: here there is
 * only the protection of the timer, used by a single task and therefore without a mutex.
 */
#include "haptic_guard.h"

#include <inttypes.h>
#include <stdbool.h>
#include "driver/gptimer.h"
#include "esp_attr.h"
#include "esp_check.h"
#include "esp_cpu.h"
#include "esp_log.h"
#include "esp_rom_sys.h"
#include "hal/systimer_ll.h"

static const char *TAG = "haptic_guard";

#define CHECK_PERIOD_US       500
/* The SYSTIMER counts the 40 MHz crystal divided by 2.5. */
#define SYSTIMER_TICKS_PER_US 16

static gptimer_handle_t s_timer;
static bool s_running;
static uint32_t s_cycles_per_us;
static uint32_t s_last_cycles;
static uint64_t s_last[SYSTIMER_LL_COUNTER_NUM];
static volatile uint32_t s_repairs;

static uint64_t IRAM_ATTR read_counter(uint32_t unit)
{
    systimer_ll_counter_snapshot(&SYSTIMER, unit);
    while (!systimer_ll_is_counter_value_valid(&SYSTIMER, unit)) {
    }
    /* The low part is read again: in the meantime another reader may have updated the copy. */
    uint32_t low;
    uint32_t high;
    uint32_t low_again = systimer_ll_get_counter_value_low(&SYSTIMER, unit);
    do {
        low = low_again;
        high = systimer_ll_get_counter_value_high(&SYSTIMER, unit);
        low_again = systimer_ll_get_counter_value_low(&SYSTIMER, unit);
    } while (low_again != low);
    return ((uint64_t)high << 32) | low;
}

static bool IRAM_ATTR check_cb(gptimer_handle_t timer, const gptimer_alarm_event_data_t *event, void *arg)
{
    (void)timer;
    (void)event;
    (void)arg;
    /* The CPU cycles come from its PLL and measure the time that has really passed. */
    const uint32_t cycles = esp_cpu_get_cycle_count();
    const uint64_t elapsed = (uint64_t)(cycles - s_last_cycles) * SYSTIMER_TICKS_PER_US / s_cycles_per_us;
    s_last_cycles = cycles;
    for (uint32_t unit = 0; unit < SYSTIMER_LL_COUNTER_NUM; ++unit) {
        uint64_t value = read_counter(unit);
        if (value < s_last[unit]) {
            /* A skipped alarm fires as soon as the counter passes it again. */
            value = s_last[unit] + elapsed;
            systimer_ll_set_counter_value(&SYSTIMER, unit, value);
            systimer_ll_apply_counter_value(&SYSTIMER, unit);
            s_repairs = s_repairs + 1;
        }
        s_last[unit] = value;
    }
    return false;
}

esp_err_t haptic_guard_init(void)
{
    s_cycles_per_us = esp_rom_get_cpu_ticks_per_us();
    const gptimer_config_t config = {
        .clk_src = GPTIMER_CLK_SRC_DEFAULT,
        .direction = GPTIMER_COUNT_UP,
        .resolution_hz = 1000 * 1000,
    };
    const gptimer_alarm_config_t alarm = {
        .alarm_count = CHECK_PERIOD_US,
        .flags.auto_reload_on_alarm = true,
    };
    const gptimer_event_callbacks_t callbacks = {
        .on_alarm = check_cb,
    };
    ESP_RETURN_ON_ERROR(gptimer_new_timer(&config, &s_timer), TAG, "timer");
    esp_err_t ret = gptimer_set_alarm_action(s_timer, &alarm);
    if (ret == ESP_OK) {
        ret = gptimer_register_event_callbacks(s_timer, &callbacks, NULL);
    }
    if (ret == ESP_OK) {
        ret = gptimer_enable(s_timer);
    }
    if (ret != ESP_OK) {
        (void)gptimer_del_timer(s_timer);
        s_timer = NULL;
    }
    return ret;
}

void haptic_guard_start(void)
{
    if (s_timer == NULL || s_running) {
        return;
    }
    s_last_cycles = esp_cpu_get_cycle_count();
    for (uint32_t unit = 0; unit < SYSTIMER_LL_COUNTER_NUM; ++unit) {
        s_last[unit] = read_counter(unit);
    }
    s_running = gptimer_start(s_timer) == ESP_OK;
}

void haptic_guard_stop(void)
{
    if (!s_running) {
        return;
    }
    (void)gptimer_stop(s_timer);
    s_running = false;
    const uint32_t repairs = s_repairs;
    s_repairs = 0;
    if (repairs > 0) {
        ESP_LOGW(TAG, "system timer repaired %" PRIu32 " times during the vibration", repairs);
    }
}
