#include "knob_input.h"

#include <stdatomic.h>
#include <stdbool.h>
#include "driver/gpio.h"
#include "esp_check.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "haptic_guard.h"
#include "knob_board.h"

static const char *TAG = "knob_input";

#define POLL_PERIOD_US    1000  /* sampling at 1 kHz */
#define DEBOUNCE_SAMPLES  2     /* equal samples before accepting a level */
/* PWR held down for OFFLEVEL (register 0x27 of the AXP2101: at least 4 s) turns the board off:
 * this time must stay well below that. */
#define BUTTON_LONG_MS    1500
/* Only cutting the current leaves the motor spinning by inertia: taps close together become a buzz.
 * Braking it keeps each one distinct. */
#define HAPTIC_BRAKE_MS     30
#define HAPTIC_SPIN_DOWN_MS 200  /* for how long, afterwards, it can still disturb the board */

/* Input with debounce. */
typedef struct {
    int gpio;
    int active;  /* level when it is pressed */
    int stable;
    int last_raw;
    int same_count;
} debounced_input_t;

/* The buttons tell the short press, which is recognized only on release, from the long one. */
typedef struct {
    bool pressed;
    int held_ms;  /* -1: released, or a press that no longer counts */
} button_t;

enum { IN_CW, IN_CCW, IN_BOOT, IN_PWR, IN_COUNT };

static debounced_input_t s_inputs[IN_COUNT];
static button_t s_buttons[IN_COUNT];
static QueueHandle_t s_queue;
static int s_haptic_in1 = -1;
static int s_haptic_in2 = -1;
static esp_timer_handle_t s_haptic_timer;
static portMUX_TYPE s_haptic_lock = portMUX_INITIALIZER_UNLOCKED;
static const uint16_t *s_haptic_pattern;
static size_t s_haptic_count;
static size_t s_haptic_index;
static atomic_bool s_haptic_active;

static void send(knob_evt_t evt)
{
    (void)xQueueSend(s_queue, &evt, 0);
}

static void poll_button(button_t *button, const debounced_input_t *in)
{
    const bool pressed = in->stable == in->active;
    if (pressed && !button->pressed) {
        button->held_ms = 0;
    } else if (pressed && button->held_ms >= 0 && ++button->held_ms >= BUTTON_LONG_MS) {
        button->held_ms = -1;
        send(KNOB_EVT_BUTTON_LONG);
    } else if (!pressed && button->held_ms >= 0) {
        button->held_ms = -1;
        send(KNOB_EVT_BUTTON);
    }
    button->pressed = pressed;
}

static void poll_cb(void *arg)
{
    (void)arg;
    poll_button(&s_buttons[IN_BOOT], &s_inputs[IN_BOOT]);
    poll_button(&s_buttons[IN_PWR], &s_inputs[IN_PWR]);
    for (int i = 0; i < IN_COUNT; ++i) {
        debounced_input_t *in = &s_inputs[i];
        int raw = gpio_get_level(in->gpio);
        if (raw != in->last_raw) {
            in->last_raw = raw;
            in->same_count = 0;
            continue;
        }
        if (in->same_count < DEBOUNCE_SAMPLES) {
            in->same_count++;
            continue;
        }
        if (raw != in->stable) {
            in->stable = raw;
            if (raw == in->active && (i == IN_CW || i == IN_CCW)) {
                send(i == IN_CW ? KNOB_EVT_CW : KNOB_EVT_CCW);
            }
        }
    }
}

static esp_err_t input_init(int index, const char *periph, int active)
{
    debounced_input_t *in = &s_inputs[index];
    ESP_RETURN_ON_ERROR(knob_board_gpio_init(periph, &in->gpio), TAG, "init %s", periph);
    ESP_RETURN_ON_ERROR(gpio_set_direction(in->gpio, GPIO_MODE_INPUT), TAG, "dir %s", periph);
    ESP_RETURN_ON_ERROR(gpio_set_pull_mode(in->gpio, GPIO_PULLUP_ONLY), TAG, "pull %s", periph);
    in->active = active;
    in->stable = gpio_get_level(in->gpio);
    in->last_raw = in->stable;
    in->same_count = DEBOUNCE_SAMPLES;
    /* PWR is also used to turn on the board: if it is still pressed at startup it is not a command. */
    s_buttons[index] = (button_t) { .pressed = in->stable == active, .held_ms = -1 };
    return ESP_OK;
}

/* The states of the DRV8837: with both inputs high the motor is shorted, and stops at once. */
static void motor_run(void)
{
    gpio_set_level(s_haptic_in2, 0);
    gpio_set_level(s_haptic_in1, 1);
}

static void motor_brake(void)
{
    gpio_set_level(s_haptic_in1, 1);
    gpio_set_level(s_haptic_in2, 1);
}

static void motor_release(void)
{
    gpio_set_level(s_haptic_in1, 0);
    gpio_set_level(s_haptic_in2, 0);
}

/* Moves to the next stretch of the pattern: the even ones turn on the motor, the odd ones brake it.
 * Once the pattern is over it brakes, then waits for the motor to be really still and removes the
 * protection. */
static void haptic_step_cb(void *arg)
{
    (void)arg;
    portENTER_CRITICAL(&s_haptic_lock);
    const size_t step = s_haptic_index++;
    const size_t count = s_haptic_count;
    uint32_t duration_ms = step < count ? s_haptic_pattern[step] : 0;
    portEXIT_CRITICAL(&s_haptic_lock);
    if (step > count + 1) {
        haptic_guard_stop();
        atomic_store(&s_haptic_active, false);
        return;
    }
    haptic_guard_start();
    if (step < count && step % 2 == 0) {
        motor_run();
    } else if (step <= count) {
        motor_brake();
        duration_ms = step < count ? duration_ms : HAPTIC_BRAKE_MS;
    } else {
        motor_release();
        duration_ms = HAPTIC_SPIN_DOWN_MS;
    }
    (void)esp_timer_start_once(s_haptic_timer, (uint64_t)duration_ms * 1000ULL);
}

static esp_err_t haptic_init(void)
{
    ESP_RETURN_ON_ERROR(knob_board_gpio_init(KNOB_BOARD_PERIPH_HAPTIC_IN1, &s_haptic_in1), TAG, "IN1");
    ESP_RETURN_ON_ERROR(knob_board_gpio_init(KNOB_BOARD_PERIPH_HAPTIC_IN2, &s_haptic_in2), TAG, "IN2");
    motor_release();
    /* Without protection a vibration can restart the board: better to do without it. */
    ESP_RETURN_ON_ERROR(haptic_guard_init(), TAG, "timer protection");
    const esp_timer_create_args_t args = {
        .callback = haptic_step_cb,
        .name = "haptic",
    };
    return esp_timer_create(&args, &s_haptic_timer);
}

void knob_haptic_play(const uint16_t *pattern, size_t count)
{
    if (s_haptic_timer == NULL) {
        return;
    }
    (void)esp_timer_stop(s_haptic_timer);
    atomic_store(&s_haptic_active, true);
    portENTER_CRITICAL(&s_haptic_lock);
    s_haptic_pattern = pattern;
    s_haptic_count = count;
    s_haptic_index = 0;
    portEXIT_CRITICAL(&s_haptic_lock);
    /* It starts from the timer task: all the motor changes happen there, one at a time. */
    (void)esp_timer_start_once(s_haptic_timer, 0);
}

bool knob_haptic_is_active(void)
{
    return atomic_load(&s_haptic_active);
}

esp_err_t knob_input_start(QueueHandle_t *queue)
{
    s_queue = xQueueCreate(32, sizeof(knob_evt_t));
    ESP_RETURN_ON_FALSE(s_queue, ESP_ERR_NO_MEM, TAG, "queue");

    if (haptic_init() != ESP_OK) {
        ESP_LOGW(TAG, "haptic motor not available");
        s_haptic_timer = NULL;
    }

    ESP_RETURN_ON_ERROR(input_init(IN_CW, KNOB_BOARD_PERIPH_KNOB_CW, 0), TAG, "");
    ESP_RETURN_ON_ERROR(input_init(IN_CCW, KNOB_BOARD_PERIPH_KNOB_CCW, 0), TAG, "");
    ESP_RETURN_ON_ERROR(input_init(IN_BOOT, KNOB_BOARD_PERIPH_BOOT, 0), TAG, "");
    ESP_RETURN_ON_ERROR(input_init(IN_PWR, KNOB_BOARD_PERIPH_POWER, 1), TAG, "");

    const esp_timer_create_args_t args = {
        .callback = poll_cb,
        .name = "knob_poll",
    };
    esp_timer_handle_t timer;
    ESP_RETURN_ON_ERROR(esp_timer_create(&args, &timer), TAG, "poll timer");
    ESP_RETURN_ON_ERROR(esp_timer_start_periodic(timer, POLL_PERIOD_US), TAG, "poll start");

    *queue = s_queue;
    return ESP_OK;
}
