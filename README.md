# agent-knob

A desk knob with a round touchscreen that works as a remote control for your coding agents. It shows which agents are working and which ones need you, plays a sound and vibrates when a request arrives, and lets you read it and answer with a turn and a tap, without going back to the keyboard.

<p align="center">
  <img src="docs/images/dial-waiting.png" width="170" alt="Two agents need you">
  <img src="docs/images/request-rest.png" width="170" alt="A request to run a command">
  <img src="docs/images/choice-approve.png" width="170" alt="Approve, selected with one turn">
  <img src="docs/images/question-choice.png" width="170" alt="A question with options">
</p>

It works with [T3 Code](https://github.com/pingdotgg/t3code), and with the [Codex](https://github.com/openai/codex) and [Claude Code](https://code.claude.com/docs) sessions open in your terminals. Any terminal will do, including sessions inside tmux, Herdr, Rex and similar tools. The Claude Code sessions of the Claude desktop app work too.

> agent-knob is an independent project. It is **not affiliated** with T3 Code / Ping, OpenAI, Anthropic or Waveshare.

## What you can do

| From the knob | T3 Code | Codex | Claude Code |
|---|:---:|:---:|:---:|
| See the agents and their status | ✓ | ✓ | ✓ |
| Approve or decline a request | ✓ | ✓ | ✓ |
| Answer a question with options | ✓ | ✓ | ✓ |
| Stop an agent | ✓ | ✓ | – |
| Be told when an agent finishes | ✓ | ✓ | – |
| Tested version | 0.1.17 | 0.180.0 | 2.1.355 |

- **One or all of them:** connect only the programs you use. With more than one, the knob tells you where each agent comes from.
- **Any terminal:** for Codex and Claude Code, agent-knob talks to the agent itself, not to the terminal. Sessions inside multiplexers and agent managers such as tmux, Herdr and Rex appear like any other, with nothing to set up there. They must run on the same Mac as the app: sessions on another machine, for example over SSH, don't appear.
- **First answer counts:** a request stays open on the computer too, and you can answer it from either place.
- **Nothing is approved automatically:** the knob sends only what you confirm.

Questions have been tested with the real Claude Code, with the real Codex and a simulated model, and with a simulated T3 Code.

## How it works

```
┌──────────────┐               ┌──────────────┐  Wi-Fi, encrypted  ┌──────────────┐
│ T3 Code      │               │ Agent Knob   │  WebSocket (TLS)   │ knob         │
│ Codex        │ ◀───────────▶ │ (Mac app     │ ◀────────────────▶ │ (ESP32-P4    │
│ Claude Code  │  on your Mac  │  + bridge)   │                    │  firmware)   │
└──────────────┘               └──────────────┘                    └──────────────┘
```

- **Agent Knob** is a menu bar app with the bridge inside. It follows the programs you connect, translates their state into a [small protocol](docs/protocol.md), and passes on what you confirm.
- **T3 Code:** the bridge pairs with it as a regular client ([details](docs/t3-integration.md)).
- **Codex:** the bridge joins the shared service that `codex` starts by itself, like a second terminal ([details](docs/codex-and-claude-code.md#codex)).
- **Claude Code:** the bridge reads the session list from `claude agents` and receives requests through a hook that the app adds to its settings ([details](docs/codex-and-claude-code.md#claude-code)).

## What you need

- **The knob:** a [Waveshare ESP32-P4-Knob-Touch-AMOLED-1.75](https://www.waveshare.com/esp32-p4-knob-touch-amoled-1.75.htm). It has a 1.75" round AMOLED touchscreen (466×466), a rotary ring with detents, a side button, a speaker, a vibration motor, a motion sensor and 2.4 GHz Wi-Fi. For everything else, see the [Waveshare documentation](https://docs.waveshare.com/ESP32-P4-Knob-Touch-AMOLED-1.75X).
- **A USB-C data cable**, to load the firmware and power the knob.
- **A Mac** with macOS 15 or later, and Xcode 26 or later to build the app. The command line tools alone are not enough.
- **[ESP-IDF](https://docs.espressif.com/projects/esp-idf/en/latest/esp32p4/index.html) v6.1.1**, CMake, Ninja and Python 3.10 or later, to build the firmware. [Step 4](#4-load-the-firmware) says how to install them.
- **At least one** of T3 Code, Codex and Claude Code.

## Getting started

### 1. Clone the repository

The Waveshare examples are a submodule, and the firmware needs them:

```bash
git clone --recurse-submodules https://github.com/ilcato/agent-knob.git
```

```bash
cd agent-knob
```

### 2. Install the Mac app

This builds Agent Knob, installs it in `~/Applications` and opens it:

```bash
mac/install.sh
```

The first build downloads a few Apple libraries from GitHub and takes a couple of minutes. If macOS asks whether Agent Knob can accept incoming connections, allow it: the knob connects to port `8787`.

The app is signed with your Apple Development certificate if you have one. Otherwise it gets a local signature: it works the same way, but macOS asks for Keychain access again after every update. To choose the signature, set `CODESIGN_IDENTITY` (`-` for the local one).

### 3. Connect your programs

Each program has its own submenu in the app, with its status next to the name.

**T3 Code**

1. In T3 Code open **Settings → Sharing & access → Authorized clients** and choose **Create link**. Leave both permissions on, **View environment** and **Operate tasks**: Agent Knob needs both.
2. In the app choose **T3 Code → Connect…** and paste the code or the link within 5 minutes.

The access renews itself as long as the app runs at least once every 30 days.

**Codex**

Choose **Codex → Connect…**. You'll see the sessions you open with `codex` in a terminal, except those started with `--no-daemon`. The Codex sessions of the ChatGPT app don't appear, because it runs a private copy of Codex. "Not running" means that Codex isn't open: the app connects by itself when you open it.

**Claude Code**

Choose **Claude Code → Connect…**. The window shows the exact lines it adds to `~/.claude/settings.json`; the rest of the file stays as it is. Sessions that are already open work too. The sessions of the Claude desktop app appear here as well; those started by T3 Code appear only under T3 Code.

**Disconnect…** removes a program's agents from the knob. For Claude Code it also removes the lines from the settings. For T3 Code, delete `agent-knob` from **Authorized clients** as well if you want to revoke the access.

### 4. Load the firmware

Connect the knob over USB-C. This replaces the firmware that comes with it; [docs/hardware.md](docs/hardware.md#restoring-the-factory-firmware) explains how to restore it.

If you don't have ESP-IDF yet, install it with these three commands. You need [Homebrew](https://brew.sh) for the first one, and the download is large. The Python that comes with macOS is too old:

```bash
brew install cmake ninja python3
```

```bash
git clone -b v6.1.1 --recursive https://github.com/espressif/esp-idf.git ~/esp/v6.1.1/esp-idf
```

```bash
~/esp/v6.1.1/esp-idf/install.sh esp32p4
```

Then, from the `agent-knob` folder, activate the environment, once per terminal. `env.sh` looks for ESP-IDF in `~/esp/v6.1.1/esp-idf`; set `KNOB_IDF_PATH` if yours is elsewhere. It prefers `python3.14`; if you installed ESP-IDF with another version, name it in `KNOB_PYTHON`, for example `KNOB_PYTHON=python3.13`.

```bash
source ./env.sh
```

```bash
idf.py -C firmware build flash
```

If the serial port doesn't show up, flip the USB-C plug on the knob: only one side is the serial port.

### 5. Set up the knob

With the app installed and the knob still connected over USB-C, in the same terminal:

```bash
python tools/provision.py
```

The script asks for your 2.4 GHz Wi-Fi network, its password and the address of the computer, then sends them to the knob together with the key that the app created. For the address and the port you can press Return to accept the ones it suggests. When macOS asks whether `security` can read the key, choose **Allow**, not **Always Allow**, which would open it to any program.

To change a setting later, run the script again and press Return to keep the others.

The knob must be able to reach the computer. Guest and IoT networks usually block this: put both on the same network, or allow TCP traffic from the knob to port `8787` of the computer.

### 6. Check that it works

The knob restarts and, after a few seconds, shows the time and your agents. The app menu says **Knob: Connected**. Now ask an agent for something that needs your approval, such as running a command: the request appears on the knob and on the computer, and you can answer it from either.

If the knob shows something else:

| On the knob | What to do |
|---|---|
| *Setup needed* | Run `python tools/provision.py`, as in step 5 |
| *No Wi-Fi* | Check the network name and password by running the script again. The network must be 2.4 GHz |
| *Can't reach the bridge* | Check that the app is running, that the knob and the computer are on the same network, and that the macOS firewall allows Agent Knob. If you typed the address, check it by running the script again |
| *Key rejected* | The knob has an old key: run the script again |
| *Version mismatch* | Update both the app and the firmware |
| *Connect a program* | Connect at least one program in the app, as in step 3 |
| *… isn't responding* | The app can't reach that program: open it, or look at its status in the app menu |

For more details choose **Show Log** in the app.

## Using the knob

| Gesture | What it does |
|---|---|
| Turn | Browse agents, the options of a request, the details or the settings |
| Tap | Open what's in the center, or confirm the selected option |
| Swipe left or right | Next or previous request |
| Swipe up | Details of a request; settings from the main screen |
| Side button | Back to the main screen, or from the details to the request; from the main screen, open the settings |
| Side button for 1.5 seconds | Turn Do not disturb on or off. Don't hold it longer: after 6 seconds the knob switches off, and pressing it again switches it back on |
| Lay it face down | Screen off and no alerts until you turn it back |
| Lift or nudge it | Wake the dimmed screen |

The ring on the main screen has one segment per agent: working, waiting for you, done, in error, or idle (a thin one). "No agents" means that no agent is open in the connected programs.

### Answering a request

1. A request opens with nothing selected, so a stray tap can't confirm anything.
2. **Turn** to choose an option, then **tap** to confirm. The selection expires after 12 seconds.
3. Amber options, such as "Always allow", need a **1.2-second press**.
4. A **padlock** means the text doesn't fit on the screen: open the details and read it to the end to unlock the option.
5. In a multiple-choice question, a tap checks or unchecks an answer and **Confirm** is the last position. With several questions, nothing is sent until **Submit answers**.
6. **Later** puts the request aside for 15 minutes.

| The knob says | What happened |
|---|---|
| *Sent* | The program accepted your answer |
| *Already answered* | The request was already closed, usually from the computer |
| *Not sent* | The answer wasn't sent or was refused: you can try again |
| *No confirmation* | The answer was sent, but its outcome is unknown. The knob never repeats it by itself: check whether the request is still there |
| *Changed: read again* | The request changed while you were reading it, so your selection was cleared |

### Stopping an agent

Open an agent that is working and hold **Stop**. In T3 Code this is the same as its Stop button; in Codex, the same as Esc in the terminal. It only stops the work you saw on the knob: if something else has started in the meantime, that keeps running.

Claude Code can't be stopped from another program. When it asks for something, **Cancel** declines the request and stops it.

### What you can only answer on the computer

These requests appear on the knob, but you answer them on the computer:

- **All programs:** requests with no text to read and questions that need a written answer. If a text is too long for the knob, you can only decline it from there.
- **Codex:** extra permissions (network, folders), MCP server requests and commands on another machine.
- **Claude Code:** requests from a subagent, plan approvals, commands outside the sandbox and overwriting an existing file.

The knob also leaves out the options that apply to a whole project in T3 Code, and the "don't ask again" choices of Claude Code.

### Alerts and settings

Approvals, questions, finished work and errors each have their own sound and vibration. A request you haven't looked at is repeated, more softly, after a few minutes. If you used the knob in the last 10 seconds and are on the main screen, you only hear a short, quiet note.

| Setting | Values |
|---|---|
| Do not disturb | Off, 1 hour, until morning, on |
| Volume | 0–5 (default 3) |
| Brightness | 1–5 (default 4) |
| Always on | Dims the screen when idle instead of switching it off (default on) |
| Quiet hours, from, until | No sound or vibration, and the screen stays off until you touch the knob (default off, 22:00–07:00) |
| About | Address, bridge and firmware version |

When Do not disturb or Quiet hours end, you get a single alert if someone is still waiting. The time comes from the computer, so after a restart Quiet hours begin only once the knob has connected.

## The Mac app

| Menu bar icon | Meaning |
|---|---|
| Filled knob | The knob and the connected programs are responding |
| Empty knob | The knob isn't connected or a program isn't responding: the menu says which |
| Triangle | Something needs you: for example, no program is connected or T3 Code needs connecting again |
| A number | How many agents are waiting for you |

- **Start at login:** turn on **Open at Login**.
- **Logs:** **Show Log** opens the bridge log. **Show Knob History** lists what you confirmed on the knob: time, program, type, decision and outcome, never the text.
- **Replace the key:** if someone else may have the knob's key, choose **Replace Knob Key…** and run `python tools/provision.py` again. If you lost the knob, change your Wi-Fi password too.
- **Update:** run `git pull` and `git submodule update --init`, then `mac/install.sh` again. For the knob, repeat the two commands that activate the environment and load the firmware: its settings stay.
- **Uninstall:** disconnect every program, which also cleans up the settings of Claude Code, and delete `agent-knob` from **Authorized clients** in T3 Code. Turn off **Open at Login**, quit the app and move it to the Trash. What remains is the item `agent-knob` in the Keychain and the folders `~/Library/Logs/agent-knob` and `~/Library/Application Support/agent-knob`.

## Security

The knob is a physical button that authorizes commands on your computer, so:

- **Connection:** it is encrypted, and the bridge and the knob recognize each other by a shared key that never travels over the network ([details](docs/protocol.md#encryption-and-authentication)). The bridge only accepts addresses on the local network or Tailscale.
- **On the Mac:** the key and the T3 Code access are in the Keychain.
- **On the knob:** the key and the Wi-Fi password are not encrypted. Whoever holds the knob can read them.
- **Before you confirm:** the bridge checks the request again just before answering it. A request that changed can't be confirmed, and a shortened one can only be declined.

What connecting each program means:

- **T3 Code:** the access is broader than what Agent Knob uses: whoever obtained it could also start and change your agents.
- **Codex:** its local service has no permissions, so any program that connects can do what you can do. The bridge sends it only a fixed set of requests. Codex tells OpenAI the names of the programs that use the service, so `agent-knob` will be among them.
- **Claude Code:** the hook talks to the bridge over a socket that only your user can open. When Agent Knob is closed the hook does nothing, and you answer on the computer as usual.

## Development

| Path | Contents |
|---|---|
| `mac/` | The menu bar app |
| `core/` | The bridge, a Swift library that builds on macOS and Linux |
| `firmware/` | The knob's firmware: ESP-IDF and LVGL 9 |
| `firmware/sim/` | A simulator that draws the screens on the computer and checks gestures and alerts |
| `e2e/` | Tests that drive the real interface against the real bridge, with fake programs |
| `tools/` | Knob setup, and the generators for screenshots, fonts and icons |
| `docs/` | Protocol, integrations, hardware notes and interface design |
| `vendor/` | Waveshare's examples (submodule) |
| `AGENTS.md` | Conventions, commands and rules for whoever works on the code |

| What | Command |
|---|---|
| Test the bridge | `swift test --package-path core` |
| Build and test the app | `mac/build.sh && mac/test.sh` |
| Build the simulator | `cmake -S firmware/sim -B firmware/build_sim -G Ninja && cmake --build firmware/build_sim` |
| Run the simulator | `firmware/build_sim/knob_sim <output-folder>` |
| Test from the gesture to the programs | `cd e2e && npm install && npm test` |
| Update the images in `docs/` | `tools/screenshots.sh` |

The simulator and the end-to-end tests need CMake, Ninja and a firmware build, which downloads the libraries they use. The end-to-end tests also need [Node.js](https://nodejs.org) 24 or later.

You can also run the bridge with sample data, without the app or any real program. Always give it a test configuration and port, so that it doesn't touch the real ones:

```bash
AGENT_KNOB_CONFIG=/tmp/agent-knob-demo.json KNOB_PORT=8799 swift run --package-path core agent-knob-bridge --demo
```

In another terminal, a fake knob prints what the real one would receive:

```bash
cd e2e && npm install && AGENT_KNOB_CONFIG=/tmp/agent-knob-demo.json KNOB_PORT=8799 npm run knob
```

## License

[MIT](LICENSE), except for:

- `firmware/main/haptic_guard.c`, adapted from Waveshare's code: [Apache 2.0](LICENSES/Apache-2.0.txt), like the examples in the submodule;
- the fonts and icons in `firmware/main/ui/fonts/`, generated from Barlow Semi Condensed and Inconsolata (OFL 1.1) and from Lucide (ISC). Their licenses are in [LICENSES.txt](firmware/main/ui/fonts/LICENSES.txt).

The Mac app includes Apple's open source Swift libraries, such as SwiftNIO and Swift Crypto, under Apache 2.0; two of them contain BoringSSL, with its own licenses. The exact versions are in `mac/Package.resolved`.

All trademarks belong to their respective owners.
