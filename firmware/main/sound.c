#include "sound.h"

#include <math.h>
#include <stdatomic.h>
#include <string.h>
#include "esp_check.h"
#include "esp_codec_dev.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "knob_board.h"

static const char *TAG = "sound";

#define SAMPLE_RATE_HZ 16000
#define CHANNELS       2
#define CHUNK_FRAMES   160
/* Peak of a note. At volume 100 the codec adds 3.6 dB (see docs/hardware.md): above 21600 it
 * distorts. */
#define AMPLITUDE      21000.0f
/* Upper octave added to the note: a speaker this small reproduces low notes poorly. */
#define HARMONIC       0.25f
/* The peak of sin(x) + 0.25 sin(2x), rounded up: the two waves don't reach it together. */
#define WAVE_PEAK      1.11f
#define ATTACK_MS      5
/* Final silence: it empties the DMA before turning off the amplifier, which would otherwise
 * cut the last note. */
#define TAIL_MS        120
#define DEFAULT_VOLUME 72

typedef struct {
    const sound_note_t *notes;
    size_t count;
    int level_percent;
} sequence_t;

static esp_codec_dev_handle_t s_speaker;
static QueueHandle_t s_queue;
static atomic_int s_volume = DEFAULT_VOLUME;

/* A note: a sine with a short attack and decay, to avoid crackles and sound like a chime. */
static esp_err_t play_note(sound_note_t note, int level_percent)
{
    int16_t samples[CHUNK_FRAMES * CHANNELS];
    const uint32_t frames = SAMPLE_RATE_HZ * note.ms / 1000;
    const uint32_t attack = SAMPLE_RATE_HZ * ATTACK_MS / 1000;
    const float amplitude = AMPLITUDE * level_percent / 100.0f / WAVE_PEAK;
    const float step = 2.0f * (float)M_PI * note.hz / SAMPLE_RATE_HZ;

    for (uint32_t offset = 0; offset < frames; offset += CHUNK_FRAMES) {
        uint32_t count = frames - offset < CHUNK_FRAMES ? frames - offset : CHUNK_FRAMES;
        for (uint32_t i = 0; i < count; ++i) {
            uint32_t frame = offset + i;
            float remaining = (float)(frames - frame) / frames;
            float envelope = frame < attack ? (float)frame / attack : remaining * remaining;
            float wave = note.hz == 0 ? 0.0f : sinf(step * frame) + HARMONIC * sinf(2.0f * step * frame);
            int16_t sample = (int16_t)(amplitude * envelope * wave);
            samples[i * CHANNELS] = sample;
            samples[i * CHANNELS + 1] = sample;
        }
        ESP_RETURN_ON_ERROR(knob_board_audio_write(s_speaker, samples, count * CHANNELS * sizeof(int16_t), NULL),
                            TAG, "writing");
    }
    return ESP_OK;
}

static esp_err_t play_sequence(sequence_t sequence)
{
    esp_codec_dev_sample_info_t format = {
        .sample_rate = SAMPLE_RATE_HZ,
        .channel = CHANNELS,
        .bits_per_sample = 16,
    };
    ESP_RETURN_ON_ERROR(knob_board_audio_set_volume(s_speaker, atomic_load(&s_volume)), TAG, "volume");
    ESP_RETURN_ON_ERROR(knob_board_audio_open(s_speaker, &format), TAG, "opening");
    esp_err_t ret = ESP_OK;
    for (size_t i = 0; i < sequence.count && ret == ESP_OK; ++i) {
        ret = play_note(sequence.notes[i], sequence.level_percent);
    }
    if (ret == ESP_OK) {
        ret = play_note((sound_note_t) { .hz = 0, .ms = TAIL_MS }, 0);
    }
    (void)knob_board_audio_close(s_speaker);
    return ret;
}

static void sound_task(void *arg)
{
    (void)arg;
    while (true) {
        sequence_t sequence;
        if (xQueueReceive(s_queue, &sequence, portMAX_DELAY) == pdTRUE) {
            (void)play_sequence(sequence);
        }
    }
}

esp_err_t sound_start(void)
{
    ESP_RETURN_ON_ERROR(knob_board_audio_dac_init(&s_speaker), TAG, "codec");
    s_queue = xQueueCreate(1, sizeof(sequence_t));
    ESP_RETURN_ON_FALSE(s_queue, ESP_ERR_NO_MEM, TAG, "queue");
    ESP_RETURN_ON_FALSE(xTaskCreate(sound_task, "sound", 4096, NULL, 6, NULL) == pdPASS,
                        ESP_ERR_NO_MEM, TAG, "task");
    return ESP_OK;
}

void sound_play(const sound_note_t *notes, size_t count, int level_percent)
{
    const sequence_t sequence = { .notes = notes, .count = count, .level_percent = level_percent };
    if (s_queue != NULL) {
        (void)xQueueSend(s_queue, &sequence, 0);
    }
}

void sound_set_volume(int percent)
{
    atomic_store(&s_volume, percent < 0 ? 0 : percent > 100 ? 100 : percent);
}
