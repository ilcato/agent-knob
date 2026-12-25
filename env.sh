# Development environment for the agent-knob firmware (ESP32-P4-Knob-Touch-AMOLED-1.75)
#
# Usage (from zsh or bash, in the project folder):
#     source ./env.sh
#     idf.py -C firmware build flash monitor
#
# Activates ESP-IDF v6.1.x, picks Python 3.14 (the one the ESP-IDF virtualenv
# was created with), turns on ccache and detects the board's serial port.
# Variables you can set before running "source":
#     KNOB_IDF_PATH   ESP-IDF path          (default: ~/esp/v6.1.1/esp-idf)
#     KNOB_PYTHON     Python interpreter    (default: python3.14)
#     ESPPORT         serial port           (default: detected automatically)

if [ -n "${ZSH_VERSION:-}" ]; then
    _knob_src="${(%):-%x}"
else
    _knob_src="${BASH_SOURCE[0]}"
fi
KNOB_ROOT="$(cd "$(dirname "$_knob_src")" && pwd)"
export KNOB_ROOT
export KNOB_WAVESHARE="$KNOB_ROOT/vendor/ESP32-P4-Knob-Touch-AMOLED-1.75"
export IDF_PATH="${KNOB_IDF_PATH:-$HOME/esp/v6.1.1/esp-idf}"

if [ ! -f "$IDF_PATH/export.sh" ]; then
    echo "ESP-IDF not found in $IDF_PATH (set KNOB_IDF_PATH)." >&2
    return 1 2>/dev/null || exit 1
fi

# ESP-IDF picks the first "python3" in the PATH: a local "shim" folder makes sure
# it is always the same version used to create the virtualenv.
_knob_python="$(command -v "${KNOB_PYTHON:-python3.14}" 2>/dev/null || command -v python3)"
_knob_shim="$KNOB_ROOT/.tools/pyshim"
mkdir -p "$_knob_shim"
ln -sf "$_knob_python" "$_knob_shim/python3"
ln -sf "$_knob_python" "$_knob_shim/python"

_knob_old_path="$PATH"
PATH="$_knob_shim:$PATH"
# The output of export.sh goes to a log: among other things it suggests uninstalling
# the "unused" tools, which other ESP-IDF versions installed on the computer may need.
if ! . "$IDF_PATH/export.sh" >"$KNOB_ROOT/.tools/activate.log" 2>&1; then
    PATH="$_knob_old_path"
    cat "$KNOB_ROOT/.tools/activate.log" >&2
    echo "ESP-IDF activation failed (log: .tools/activate.log)." >&2
    return 1 2>/dev/null || exit 1
fi
# Removes the shim from the PATH: from here on "python" is the one in the ESP-IDF virtualenv.
PATH="$(printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$_knob_shim" | paste -sd ':' -)"
export PATH

export IDF_CCACHE_ENABLE=1
# Default target for projects without CONFIG_IDF_TARGET in their sdkconfig.defaults
# (many Waveshare examples). It only counts when "sdkconfig" doesn't exist yet.
export IDF_TARGET=esp32p4

# Serial port: the board's CH343P shows up as /dev/cu.usbmodem* (or
# /dev/cu.wchusbserial* with the WCH driver). If it isn't there, flip the USB-C plug.
if [ -z "${ESPPORT:-}" ]; then
    _p="$(find /dev -maxdepth 1 \( -name 'cu.wchusbserial*' -o -name 'cu.usbmodem*' \) 2>/dev/null | sort | head -n 1)"
    [ -n "$_p" ] && export ESPPORT="$_p"
fi

# Enters the folder of a Waveshare example: knob_example 11
knob_example() {
    _d="$(find "$KNOB_WAVESHARE/examples/esp-idf" -maxdepth 1 -type d -name "$(printf '%02d' "$1")_*" 2>/dev/null | head -n 1)"
    if [ -z "$_d" ]; then
        ls "$KNOB_WAVESHARE/examples/esp-idf"
        return 1
    fi
    cd "$_d" || return 1
    echo "$_d"
}

echo "ESP-IDF $(cd "$IDF_PATH" && git describe --tags 2>/dev/null) | $(python --version 2>&1) | port: ${ESPPORT:-no board found}"

unset _knob_src _knob_python _knob_shim _knob_old_path _p
