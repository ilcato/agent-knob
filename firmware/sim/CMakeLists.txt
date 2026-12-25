# Draws the knob's screens on the computer and saves them as images, without the board:
#
#   cmake -S firmware/sim -B firmware/build_sim -G Ninja && cmake --build firmware/build_sim
#   firmware/build_sim/knob_sim output-folder
#
# Uses LVGL and cJSON, downloaded by "idf.py build" into firmware/managed_components.
cmake_minimum_required(VERSION 3.16)
project(knob_sim C)

set(CMAKE_C_STANDARD 17)
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE RelWithDebInfo)
endif()

set(MAIN ${CMAKE_CURRENT_LIST_DIR}/../main)
set(COMPONENTS ${CMAKE_CURRENT_LIST_DIR}/../managed_components)
set(LVGL ${COMPONENTS}/lvgl__lvgl)

file(GLOB_RECURSE LVGL_SOURCES ${LVGL}/src/*.c)
add_library(lvgl STATIC ${LVGL_SOURCES})
target_include_directories(lvgl PUBLIC ${LVGL} ${CMAKE_CURRENT_LIST_DIR})
target_compile_definitions(lvgl PUBLIC LV_CONF_INCLUDE_SIMPLE)
target_compile_options(lvgl PRIVATE -w)

file(GLOB UI_SOURCES ${MAIN}/ui/*.c ${MAIN}/ui/fonts/*.c)
add_executable(knob_sim sim.c sim_answers.c sim_quiet.c sim_motion.c sim_stop.c sim_sources.c sim_link.c ${UI_SOURCES} ${MAIN}/knob_state.c ${MAIN}/knob_response.c ${MAIN}/motion.c
               ${COMPONENTS}/espressif__cjson/cJSON/cJSON.c)
target_include_directories(knob_sim PRIVATE ${CMAKE_CURRENT_LIST_DIR} ${MAIN} ${MAIN}/ui
                           ${COMPONENTS}/espressif__cjson/cJSON)
set_source_files_properties(${COMPONENTS}/espressif__cjson/cJSON/cJSON.c PROPERTIES COMPILE_OPTIONS -w)
target_compile_options(knob_sim PRIVATE -Wall -Wextra -fsanitize=address,undefined)
target_link_options(knob_sim PRIVATE -fsanitize=address,undefined)
target_link_libraries(knob_sim PRIVATE lvgl m)
