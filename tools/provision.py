#!/usr/bin/env python3
"""Configures the knob over the serial port: Wi-Fi, bridge address and key.

Usage, with the board connected and the agent-knob firmware already flashed:

    source ./env.sh && python tools/provision.py

The Wi-Fi password is typed without being shown and goes only to the board (NVS memory).
The bridge creates its key the first time it starts. It is in the Keychain, and macOS asks your
permission to read it; for a test bridge, it is in the file given in AGENT_KNOB_CONFIG.

If the board is already configured, Return leaves each network setting as it is: to send it
only a new key, just press it at every question.
"""

import argparse
import getpass
import json
import os
import pathlib
import subprocess
import sys
import time

import serial  # pyserial, included in the ESP-IDF environment

PREFIX = "@agentknob "


def keychain_key() -> str:
    """The key in the Keychain, where the Mac app keeps it; "" if it isn't there (mac/Sources/KeychainStore.swift)."""
    if sys.platform != "darwin":
        return ""
    find = ["security", "find-generic-password", "-s", "agent-knob", "-a", "knob-key"]
    # Without -w it only says whether the item exists, and doesn't ask for permissions.
    if subprocess.run(find, capture_output=True).returncode != 0:
        return ""
    print("macOS asks whether `security` can read the Agent Knob key: choose Allow.")
    print("With “Always Allow”, from then on any program could read it.")
    found = subprocess.run([*find, "-w"], capture_output=True, text=True)
    if found.returncode != 0:
        raise PermissionError("Keychain access not allowed")
    return found.stdout.strip()


def bridge_key() -> str:
    """The key in the Keychain or, for a test bridge, in the file given in AGENT_KNOB_CONFIG; "" if there is none."""
    if path := os.environ.get("AGENT_KNOB_CONFIG"):
        return json.loads(pathlib.Path(path).read_text())["knobPsk"]
    return keychain_key()


# Maximum lengths accepted by the firmware (app_config_t), in bytes.
LIMITS = {"ssid": 32, "password": 64, "host": 63, "psk": 32}
UNCHANGED = "leave as it is"


def default_host() -> str:
    """The Mac's Bonjour name: it stays valid even if the IP address changes."""
    try:
        name = subprocess.run(
            ["scutil", "--get", "LocalHostName"], capture_output=True, text=True, check=True
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return ""
    return f"{name}.local" if name else ""


def ask(prompt: str, default: str = "") -> str:
    answer = input(f"{prompt} [{default}]: " if default else f"{prompt}: ").strip()
    return answer or default


def ask_network(configured: bool, ssid: str) -> dict:
    """The network settings. Those that must stay as they are on the board are missing."""
    config: dict = {}
    ssid = ask("Wi-Fi network name", ssid or (UNCHANGED if configured else ""))
    if ssid != UNCHANGED:
        config["ssid"] = ssid
        config["password"] = getpass.getpass("Password (it isn't shown): ")
    host = ask("Address of the computer with the bridge", UNCHANGED if configured else default_host())
    if host != UNCHANGED:
        config["host"] = host
    default_port = os.environ.get("KNOB_PORT") or (UNCHANGED if configured else "8787")
    port = ask("Bridge port", default_port)
    if port != UNCHANGED:
        config["port"] = int(port)
    return config


def wait_reply(port: serial.Serial, seconds: float, repeat: str = "") -> str:
    """Waits for a firmware line with the prefix, ignoring the logs."""
    deadline = time.monotonic() + seconds
    next_send = 0.0
    while time.monotonic() < deadline:
        if repeat and time.monotonic() >= next_send:
            port.write(f"\n{PREFIX}{repeat}\n".encode())
            next_send = time.monotonic() + 1
        line = port.readline().decode(errors="replace").strip()
        if line.startswith(PREFIX):
            return line[len(PREFIX):]
    return ""


def main() -> int:
    parser = argparse.ArgumentParser(description="Sets up the knob: Wi-Fi network, bridge address and key.")
    parser.add_argument("--port", default=os.environ.get("ESPPORT"), help="serial port")
    parser.add_argument("--ssid", default="", help="Wi-Fi network name, case-sensitive")
    args = parser.parse_args()
    if not args.port:
        print("Serial port not found: flip the USB-C plug or give --port.", file=sys.stderr)
        return 1
    try:
        key = bridge_key()
    except (OSError, ValueError, KeyError, PermissionError) as error:
        print(f"Bridge key not read: {error}.", file=sys.stderr)
        return 1
    if not key:
        print("Bridge key not found: open the Agent Knob app once.", file=sys.stderr)
        return 1

    port = serial.Serial(timeout=0.2)
    port.port = args.port
    port.baudrate = 115200
    # DTR and RTS control reset and programming mode: they must be left at rest.
    port.dtr = False
    port.rts = False
    port.open()
    with port:
        reply = wait_reply(port, 15, repeat="?")
        if not reply.startswith("ready"):
            print("The knob doesn't respond: is the agent-knob firmware flashed?", file=sys.stderr)
            return 1
        version, state = reply.split()[1:3]
        print(f"Knob found (firmware {version}). The Wi-Fi must be 2.4 GHz.")
        if state != "empty":
            print("It's already configured: press Return to leave a setting as it is.")
        config = {**ask_network(state != "empty", args.ssid), "psk": key}
        for name, limit in LIMITS.items():
            if len(str(config.get(name, "")).encode()) > limit:
                print(f"Value too long: {name}", file=sys.stderr)
                return 1
        port.reset_input_buffer()
        port.write(f"\n{PREFIX}{json.dumps(config)}\n".encode())
        reply = wait_reply(port, 5)
    if reply != "ok":
        print(f"Configuration not saved: {reply or 'no response'}", file=sys.stderr)
        return 1
    print("Saved. The knob restarts and connects.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
