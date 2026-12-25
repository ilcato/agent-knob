/* Minimal stand-in to compile knob_state.c outside ESP-IDF. */
#pragma once

#include <stdlib.h>

#define MALLOC_CAP_SPIRAM 0
#define heap_caps_calloc(count, size, caps) calloc(count, size)
#define heap_caps_free(pointer) free(pointer)
