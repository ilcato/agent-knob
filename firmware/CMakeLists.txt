cmake_minimum_required(VERSION 3.16)

# Waveshare's shared board component (knob_board): board manager,
# CO5300/CST9217 drivers, LVGL adapter and the board's sdkconfig.defaults.
include("${CMAKE_CURRENT_LIST_DIR}/../vendor/ESP32-P4-Knob-Touch-AMOLED-1.75/examples/esp-idf/common/knob_board/project.cmake")

# Wi-Fi through the ESP32 coprocessor (knob_wireless component, based on
# esp-extconn). Its settings go before ours, which correct them.
# The copy of esp-extconn from the factory firmware replaces the published one (0.3.3): with
# ESP-IDF 6 only the former tells the coprocessor the access point, and without it every attempt to
# join the Wi-Fi fails with reason 2 (see the comment in its src/trans_wifi.c).
list(APPEND EXTRA_COMPONENT_DIRS "${KNOB_BOARD_COMMON_DIR}/knob_wireless"
                                 "${KNOB_BOARD_COMMON_DIR}/../../factory/components/esp-extconn")
list(REMOVE_ITEM SDKCONFIG_DEFAULTS "${CMAKE_CURRENT_LIST_DIR}/sdkconfig.defaults")
list(APPEND SDKCONFIG_DEFAULTS
    "${KNOB_BOARD_COMMON_DIR}/knob_wireless/sdkconfig.defaults.wireless"
    "${CMAKE_CURRENT_LIST_DIR}/sdkconfig.defaults")

# Version sent to the bridge in the greeting.
set(PROJECT_VER "1.0.0")

include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(agent_knob)
