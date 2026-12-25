# AGENTS.md

Instructions for the coding agents that work on agent-knob: a knob with a round screen (Waveshare ESP32-P4-Knob-Touch-AMOLED-1.75) that acts as a remote control for T3 Code and for the Codex and Claude Code sessions open in terminals, or in the Claude desktop app.

Also read `README.md` for the overall picture and the documents in `docs/`:
- `docs/hardware.md`: pinout and peculiarities of the board;
- `docs/t3-integration.md`: how T3 Code exposes threads, pending requests and options;
- `docs/protocol.md`: the protocol between bridge and knob;
- `docs/codex-and-claude-code.md`: how the bridge connects to Codex and Claude Code, their limits, how to test them, and why Herdr, Rex and the ChatGPT app aren't connected;
- `docs/ui-design.md`: the interface: screens, gestures, alerts, and the rules behind them.

## Components

- `core/`: the bridge in Swift, as a library (`AgentKnobCore`) used by the Mac app. It must keep compiling on Linux: only SwiftNIO, NIOSSL, swift-crypto and Foundation, no Apple-only frameworks.
- `e2e/`: end-to-end tests in Node 24 and TypeScript (run directly by `node`, with no build): the knob's real interface and the real bridge against fake programs. There is also a fake knob for the terminal.
- `mac/`: the menu bar app (`MenuBarExtra`, without an Xcode project): menu, pairing, log, open at login, Keychain. The bridge runs in its same process. `Contents/Helpers` contains `agent-knob-claude-hook`, the program of the Claude Code hook (`mac/Hook`, `core/Sources/ClaudeHook`).
- `firmware/`: ESP-IDF v6.1.1 project for ESP32-P4 with LVGL 9.5.
- `vendor/ESP32-P4-Knob-Touch-AMOLED-1.75/`: read-only Waveshare submodule, not to be modified.
  - It is pinned to commit `7671170`, the tested one.
  - A later revision, `626e5d7` ("refactor/board-manager"), requires `idf.py bmgr -b esp32_p4_knob_touch_amoled_1_75` in the project folder and adds `common/knob_board_pack`.
  - Update the submodule only as a separate task, verifying build and boot.

## Environment

- Activation: `source ./env.sh` (zsh or bash). Every `idf.py` command must run in a shell that has loaded it, for example `zsh -c 'source ./env.sh && idf.py -C firmware build'`.
- **ESP-IDF:** v6.1.1. `env.sh` looks for it in `~/esp/v6.1.1/esp-idf` (`KNOB_IDF_PATH` changes it) and prefers Python 3.14 (`KNOB_PYTHON` changes it), with a shim in `.tools/pyshim`.
- **Serial port:** `$ESPPORT`, detected by `env.sh` (`/dev/cu.usbmodem*`, CH343P chip). If it doesn't appear, the USB-C plug must be flipped over.
- **Flashing overwrites the firmware on the board: always ask the user first.** Restoring the factory firmware is described in `docs/hardware.md`.
- **Core** (in `core/`):
  - `swift test` before handing over; if you can, on Linux too (image `swift:6.4-noble`, with `--network host`: the tests use IPv6): it has already found errors that didn't show up on macOS. On Linux some tests time out now and then, mostly in `ClaudeSourceTests`: run them again;
  - `AGENT_KNOB_CONFIG=<file> KNOB_PORT=<port> swift run agent-knob-bridge --demo` starts the bridge without the app; without `--demo` it connects to the T3 whose credentials are in that file (to create them, connect T3 from the app started with the same `AGENT_KNOB_CONFIG`), with `--codex` to the Codex service in `CODEX_HOME`, with `--claude` to the Claude Code sessions in `CLAUDE_CONFIG_DIR`. Always give a test `CODEX_HOME` and a test `CLAUDE_CONFIG_DIR`: without them, the user's own would be used. `--print-claude-hook` writes the hook to put in the test `settings.json`; with the same `AGENT_KNOB_CONFIG` and `KNOB_PORT`, `npm run knob` is the fake knob;
- **End to end** (`npm test` in `e2e/`, after `npm install`; about 20 seconds): connects the knob's real interface (`knob_sim --link`) to the real bridge, with the real encryption, and checks what reaches a fake T3 (`fake-t3.ts`), a fake Codex (`fake-codex.ts`) and a fake Claude Code (`fake-claude.ts`, with the real hook): at most one command for each confirmation, and it is the one read on the screen. It covers answers (`answers.e2e.ts`), "Stop" (`stop.e2e.ts`), Codex (`codex.e2e.ts`) and Claude Code (`claude.e2e.ts`).
  - Run it after every change to the answers, in `firmware/main/`, in `core/` or to the protocol. It doesn't use the board, the app, the real configuration or T3. It needs a firmware build, which downloads LVGL.
  - `npm test -- --test-name-pattern='truncated text'` runs only the cases with that name; `KNOB_E2E_SEED=7,8` changes the random gestures. `npm run typecheck` checks the types.
  - The fake T3 follows what was read in T3's source, the fake Codex and Claude Code what the real ones were seen doing: they don't replace a test with the real programs.
- **Real Codex, without an account:** it is tested with its own `HOME` and `CODEX_HOME` and a fake Responses service set in `config.toml`; how, in `docs/codex-and-claude-code.md`. `codex` turns on the shared service of that `CODEX_HOME` by itself: at the end it must be stopped with `codex app-server daemon stop`, in the same environment. Never touch the user's.
- **Real Claude Code, without an account:** with `env -i`, its own `HOME` and `CLAUDE_CONFIG_DIR`, `ANTHROPIC_BASE_URL` pointing to a fake Messages service and a fake `ANTHROPIC_AUTH_TOKEN`; how, in `docs/codex-and-claude-code.md`. The environment must be clean: the `CLAUDE_*` variables of the session you are working from would change the result. Never touch `~/.claude`.
- **Mac app:**
  - Xcode is required: with the command line tools alone, support for SwiftUI macros is missing.
  - `mac/build.sh` creates it in `mac/build/`, `mac/test.sh` tests its menu and Keychain with the real bridge, on a temporary Keychain. Run both after every change to `mac/` or `core/`.
  - `mac/install.sh` installs it in `~/Applications`, in place of the one in use: **always ask the user first**, also for turning on open at login.
  - To try it by hand: `open -n --env KNOB_PORT=8799 --env AGENT_KNOB_CONFIG=<file> "mac/build/Agent Knob.app" --args --demo`. Without `--demo`, add a test `T3_URL`, a test `CODEX_HOME` and a test `CLAUDE_CONFIG_DIR`.
  - The installed app doesn't change when you modify the bridge: it must be reinstalled.
- **Local secrets:** the knob's key and the T3 credentials are in the Keychain, under the `agent-knob` items. Don't read or print them. **Always start the bridge with `AGENT_KNOB_CONFIG` (this also applies to `tools/provision.py`) and `KNOB_PORT`** pointing to a test file and a test port: without them, you would use the real configuration and port 8787, which the app occupies.
- **Crash:** the state of the tasks stays in the `coredump` partition; read it with `idf.py -C firmware coredump-info`. It contains the stacks of the tasks, which a crash also prints on the serial port: no password or key must be in a local variable, and neither output is to be shared or published.
- **Board configuration:** `python tools/provision.py` asks for the Wi-Fi password: the user runs it. On a board that is already configured, pressing Return at every question sends only the key.
- **`firmware/sdkconfig`** is generated: after a change to `sdkconfig.defaults` it must be deleted, otherwise the old settings remain.
- **A new source file** in `firmware/main/` enters the build only after `idf.py -C firmware reconfigure`.

## T3 Code

- The bridge connects as a paired client, with a single access and two permissions, `orchestration:read` and `orchestration:operate`: if one is missing it is an error, never read-only access (`docs/t3-integration.md`). **Never send commands to the real T3**: answers and stops are tested with `FakeT3` (`core/Tests`), real ones only with the user present. Pairing produces a single-use code or link that must be treated like a password. Generating it is the user's job: ask them for it, don't look for tokens in `~/.t3`.
- T3's client↔server protocol is internal and changes often. Exact references in `docs/t3-integration.md`. Before implementing, check the source of `pingdotgg/t3code` (folders `packages/contracts` and `packages/client-runtime`).

## Hardware (from `knob_board.h` and the Waveshare documentation)

- **Display:** 466×466, CO5300 on 1-lane MIPI-DSI. CST9217 touch on I2C 0x5A.
- **Knob:** two separate switches, not a quadrature encoder. GPIO20 = CW, GPIO21 = CCW, active low, one pulse per detent. It doesn't appear to be pressable.
- **DRV8837 haptic motor:** IN1 GPIO22, IN2 GPIO23. Below a pulse of about 40 ms it can hardly be felt. Turn it on only with `knob_haptic_play()`: without the protection of `haptic_guard` the motor can restart the board (see `docs/hardware.md`).
- **Buttons:** with the board closed only PWR can be reached, a real button on the side of the case. BOOT is in a pinhole (it takes a paper clip): it does the same things, but don't rely on it in the interface.
  - PWR is on GPIO2 and is HIGH when pressed. It is also connected to PWRON of the AXP2101, which turns the board off if it is held for 6 seconds (see `docs/hardware.md`): don't assign it presses longer than 2 seconds.
  - BOOT is on GPIO35, active low.
  - In the knob's texts don't name either of them: say "side button".
- **Audio:** playback with ES8389 and amplifier (PA_EN on GPIO53). I2S: MCLK 13, BCLK 12, WS 10, DOUT 9, DIN 11. References in Waveshare examples 13 and 16.
- **Wi-Fi and Bluetooth:** they go through the ESP32 coprocessor (`knob_wireless` component, based on `esp-extconn`; Bluetooth is disabled). References in examples 03 and 16. The coprocessor receives its firmware from the P4 over SDIO at every boot.
- **Shared I2C bus** (SDA GPIO7, SCL GPIO8): ES8389 0x10, ES7210 0x40, AXP2101 0x34, PCF85063 0x51, QMI8658 0x6B.
- In the code use the board manager names (`KNOB_BOARD_PERIPH_*`, `KNOB_BOARD_DEVICE_*`), not the GPIO numbers.

## Firmware conventions

- LVGL 9 is managed by `esp_lvgl_adapter`. Outside callbacks, take `knob_board_display_lock(-1)` before touching LVGL objects and release it with `knob_board_display_unlock()`. LVGL callbacks and `lv_timer`s already run with the lock taken.
- The point arrays passed to `lv_draw_line` and to the other drawing functions must be static: the drawing happens later.
- `CONFIG_FREERTOS_HZ=1000`. With 100 Hz, `pdMS_TO_TICKS(x)` is 0 for x < 10 ms and a loop of short `vTaskDelay` calls triggers the watchdog. To wait, use blocking waits (queues, notifications).
- Modules in `firmware/main/`, to be reused:
  - `knob_input`: knob, button and non-blocking vibration, also in patterns (`knob_haptic_play`); `haptic_guard` protects the system timer while the motor runs;
  - `sound`: short sounds; `alerts`: sound and vibration of each alert;
  - `app_config`: settings in NVS and configuration over serial;
  - `net_wifi`, `bridge_client`: network, encryption and bridge protocol; `knob_state`: the state in C structs; `knob_response`: the message of an answer;
  - `imu`: accelerometer reading; `motion`: recognizes the gestures (face down, lifted or nudged) and doesn't depend on the board. The thresholds are only in `motion.c`;
  - `ui/`: the interface of `docs/ui-design.md`. `ui.c` is the state machine, `ui_views.c` draws, `ui_touch.c` filters the touches. It doesn't depend on the board.
- The network modules and the knob deliver events to `app_main`, which passes them to the interface with the LVGL lock taken. The received state belongs to the interface.
- **Answers:** a wrong confirmation runs a command on the user's computer. Rules to keep in `ui/`:
  - an answer is sent only by `submit()` in `ui.c`, called by `press()`, which rechecks read-only, padlock, minimum choices and type of gesture;
  - every change to what a tap would do goes through `set_focus()` or `show()`, which change the scene: a contact that started in another scene doesn't count;
  - a change not caused by the user also calls `guard_appearance()`;
  - the long press completes on a real touch sample, never because time has passed; after a failed reading (`ui_touch_lost()`) the contact doesn't start again until the touch controller says that the screen is clear;
  - on a text that has just appeared, detents are ignored for a moment too (`new_text()`, `guard_appearance()`): the user chooses only what has been seen at rest;
  - a request is considered answered only if it disappears and its thread remains: if they disappear together it is the program that is missing, and a confirmation in transit becomes "No confirmation";
  - no answer is ever repeated by itself, and `bridge_client_respond()` discards it if the connection has changed;
  - a new protection needs its own test in `firmware/sim/sim_answers.c`. The random gesture test changes sequence with `KNOB_SIM_SEED=<number>`.
- **Encryption:** TLS 1.2 with a pre-shared key, without certificates. `KnobTLS.swift` and `bridge_client.c` must make the same choices; rules and reasons in `docs/protocol.md`. Don't add suites without PSK or an unencrypted connection, not even for tests.
- **Texts and languages:** the screens contain no texts, they use `TR(field)`. There is one table per language; the only one is `ui_strings_en.c`. A new text must be added to `ui_strings.h` and to every table; `ui_strings.h` says how to add a language. The bridge doesn't write texts meant for the knob, but it does send it the names of the programs: there are none in the firmware (`sourceName`, `origin`), and every text that contains one also has a version without it, for a bridge that doesn't send it.
- **Simulator:** draws the screens on the computer and checks sounds, brightness, reminders and answers (only one for each confirmation, none for accidental gestures). Run it after every change to `ui/`:
  `cmake -S firmware/sim -B firmware/build_sim -G Ninja && cmake --build firmware/build_sim && firmware/build_sim/knob_sim <folder>`. It also checks that no language is missing any texts. After a visible change, `tools/screenshots.sh` updates `docs/images`.
- **Fonts and icons** (`firmware/main/ui/fonts/`) are generated: don't edit them by hand, use `tools/fonts` (`npm install && npm run build`).

## Core conventions

- **Answers and stops** (`AnswerDesk.swift`, `T3/T3Source.swift`, `T3/T3Commands.swift`): a wrong confirmation runs a command on the user's computer, or stops the wrong run. Rules to keep; where they mention answers, they apply to stops too:
  - the bridge rechecks everything and rereads the request from T3 an instant before sending the answer;
  - an answer is sent only once: no queues, no resends, a new `commandId` for each confirmation. After 3 seconds, or after the Mac has been asleep, it is no longer sent;
  - for a request with a truncated text only a decline is accepted, whatever its kind: the other kinds can contain commands too;
  - a renewed token is saved with `ConfigStore.replace`, never with `save`: otherwise a connection that was just removed would come back by itself;
  - an uncertain outcome is never made up: nothing reaches the knob and `unconfirmed` stays in the log;
  - `result` is sent before the `state` in which the request disappears (`Hub.answerStarted` and `answerEnded`);
  - a request is answerable only if `Translation.isAnswerable` says so: when in doubt it stays read-only;
  - either all the T3 permissions are there or the connection isn't valid: an incomplete code isn't saved, credentials without `scopes` count as incomplete, a permission denied later closes everything (`SourceState.incomplete`). It isn't a T3 that is off (`offline`);
  - a stop names one specific run (`stopId`, derived from `activeRunId`): never `thread.stop`, which stops whatever is in progress;
  - every new rule needs its own test in `AnswerTests.swift`.
- **Connecting a program:** the path is the same for all of them: not connected → `connect` → connected → `disconnect`. Rules to keep:
  - the differences are declared by the source in `SourceTraits`: whether a code is needed (`connection`), whether it can be answered (`isControllable`) and stopped (`canStop`). Neither the app nor `Hub` recognizes a program by its id: the id is used only to find its texts;
  - the state is given by the source (`SourceState`): `notRunning` is a program that is closed, and that is fine; `offline` one that should respond and doesn't; `revoked` one that must be connected again; `incomplete` one that doesn't give all the permissions: it must be connected again and meanwhile it shows nothing;
  - what is connected is determined by the credentials for T3 (`ConfigStore`), by `ConnectionMemory` for the others.
- **A new program:** first read `docs/codex-and-claude-code.md`. If its socket gives full access to the account, only a few fixed requests reach it, written in a single file. What it doesn't say isn't made up: without the text of a request `kind` is `unknown`, without a date `since` and `createdAt` are absent. The ids have a prefix of their own. If it can't be answered, the requests are `readOnly` and the source isn't an `AnsweringSource`: `SourcesTests.swift` checks this.
- **Several programs together** (`Hub.merge`): only the connected ones count, and none counts more than the others because of its position. If the ones that respond have no agents and another one isn't responding, the knob says which (`sourceName`). To the knob, a request that disappears from the state is "Already answered", but only if its thread remains. Therefore:
  - the agents of a program that went down remain for 20 seconds, longer than the first attempts to reconnect (`Retry`);
  - after that, for an `offline` one, the requests, the errors and the finished runs still to be looked at remain; only the working agents and the idle ones disappear. An answer gets `offline`, with the name of the program. For a `notRunning` one nothing remains: its agents closed with it;
  - if there aren't enough slots, the requests of the programs that can be answered (`isControllable`) come first;
  - `origin` is written by `Hub`, for all the agents, only if at least two programs are visible.
- **Answer log:** kind, decision and outcome, never the texts of commands or questions. `bridge.log` must not report T3's error messages about an answer either: they can contain the question.

- **Codex** (`Codex/`): the bridge is a second client of the shared service, whose socket gives full access. Rules to keep:
  - only what is in `CodexRequests.swift` is sent: its types are created only there, and the fake Codexes reject any other request or parameter;
  - a session is followed (`thread/resume`) only while it is waiting for the user, and then it is released: as long as it is followed it stays loaded, and another program can't open it. No setting is specified in that request, because it would change for everyone;
  - requests the bridge doesn't know are never answered, not even with an error: it would count as an answer for the terminal too;
  - the reread before answering is another `thread/resume`, which sends the still open requests again; if the request doesn't come back, nothing is sent;
  - an answer has no confirmation: the outcome is derived from `serverRequest/resolved` and from how the step ends (`CodexWatch`);
  - a request that grants anything beyond what can be read stays read-only. If a command runs from a folder other than the session's, this must be stated (`Texts.command`).
- **Claude Code** (`Claude/`): the state comes from `claude agents --json --all`, the requests from the `PermissionRequest` hook. The hook is a way to approve commands. Rules to keep:
  - **it must never delay the dialog in the terminal:** when in doubt it exits at once without saying anything, with code 0. For a subagent, Claude Code opens the dialog only when the hook has finished, so there it never waits; if the session doesn't show as `waiting` within 1.5 seconds, the bridge lets the hook go;
  - the socket is in a folder that only the user can open, and a decision is sent only by `respond`;
  - a request is closed when the session is no longer `waiting`: with "Yes" in the terminal the hook doesn't know;
  - of two requests open in the same session only the last one to arrive is certain: the other comes back if, once the last one is closed, the session is still waiting;
  - the sessions of the terminals and those of the Claude desktop app are shown. Those driven by another program (T3) aren't, and there the hook does nothing. They are told apart by `CLAUDE_CODE_ENTRYPOINT`, in the hook, and by the path and arguments of the process, in the bridge: the two criteria must agree, otherwise a request is visible but can't be answered;
  - Claude Code's `sessions` folder isn't documented: it is used only to know when to call `claude agents` again, never as data;
  - the hook gets a single decision, with an expiry: it may be stalled and read it later. If the confirmation is missing, that request can be answered only from the terminal;
  - `accepted` needs proof: the session has stopped waiting, or is asking for something new. If only earlier requests remain open the outcome is `unconfirmed`;
  - a request with a field the bridge doesn't know, or with a difference that can't be seen, stays read-only.
- **Agent texts:** look for line breaks in the `unicodeScalars`. For Swift `\r\n` is a single `Character`, and `contains("\n")` doesn't find it: a text could pass itself off as another field.
- **Settings of another program** (`ClaudeSettings.swift`, `JSONEditor.swift`): they are changed only with Connect… and Disconnect…, after showing the user what will change (`settingsChange`). The rest of the file doesn't change by a single byte; a file that isn't fully understood isn't touched. The tests are in `ClaudeSettingsTests.swift`.
- **Agent and program with the same name:** `Hub` compares them, with one rule that applies to all (`provider` empty if `origin` already says it). Don't add cases tied to a name.

## Mac app conventions

- **Texts:** only in `mac/Resources/<language>.lproj/Localizable.strings`, used with `tr("key")`. English is there; for another language a new folder is enough, and macOS chooses it. `mac/build.sh` stops if a language is missing a text.
- **Bridge and interface:** the app starts `KnobBridge` and receives its states (`BridgeStatus`): codes and numbers, not texts. The decisions about restarting are in `mac/Sources/Bridge.swift`.
- **Keychain:** two items of the `agent-knob` service: `knob-key` and `t3`. `tools/provision.py` uses the name of the first one: keep them aligned. macOS recognizes the app by its signature.
- **Several programs:** `BridgeStatus` contains a list of sources (`sources`): T3 Code, Codex and Claude Code. To add one you need a type that conforms to `ConnectableSource` (`AnsweringSource` if it can also be answered), to pass to `KnobBridge`. The submenu (`StatusMenu`) and the window (`ConnectView`) already work with what it declares in `SourceTraits`. If needed, its texts are added with the id at the end: `connect.about.<id>`, `connect.steps.<id>`, `connect.done.closed.detail.<id>`, `disconnect.detail.<id>`; without them, the generic ones apply.
- **User choices** that aren't secret, such as the programs connected without credentials (`ConnectionPreferences`: Codex and Claude Code): `ConfigLocation.preferences()`. With `AGENT_KNOB_CONFIG` they are kept next to that file, and don't touch those of the installed app. `KNOB_TEST_IMAGES=<folder>` saves the windows as images.

## Scope

- **Microphone:** not used. No voice answers and no recording.
- **Language:** everything in the repository is in English: documentation, code comments, log lines, test names, commit messages.
- **Documentation:** it describes only what exists, with no history or plans: update it when something the user sees changes. The details of the board are in `docs/hardware.md`.
- **Herdr, Rex and the ChatGPT app:** they aren't connected. The reasons are in `docs/codex-and-claude-code.md`.
- The interface follows `docs/ui-design.md`: change the two together.
- No secrets in the repository or in commits: no T3 tokens, no bridge keys, no Wi-Fi passwords.
