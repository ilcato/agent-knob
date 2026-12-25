# agent-knob interface

This document describes the knob's interface as the firmware draws it on the 466×466 round display: screens, navigation, inputs, alerts and errors, with the measurements and timings used in the code. The code is in `firmware/main/ui/`. The data comes from the bridge, with the messages described in [protocol.md](protocol.md).

The images come from the simulator, which runs the same code as the board. `tools/screenshots.sh` regenerates them.

1. [The idea in five rules](#1-the-idea-in-five-rules)
2. [The circle: measurements and zones](#2-the-circle-measurements-and-zones)
3. [Colors, fonts and icons](#3-colors-fonts-and-icons)
4. [Navigation and states](#4-navigation-and-states)
5. [Screens](#5-screens)
6. [Long texts](#6-long-texts)
7. [Inputs](#7-inputs)
8. [Alerts](#8-alerts)
9. [Connection and errors](#9-connection-and-errors)
10. [Animations](#10-animations)
11. [How it is built](#11-how-it-is-built)
12. [Why it works this way](#12-why-it-works-this-way)

## 1. The idea in five rules

1. **The ring is the knob.** The ring on the edge of the screen shows what the knob is moving: the agents in the Dial, the options in a Request, the position in the text of the Detail, the value in the Settings. It moves in the same direction as the hand.
2. **Turn to choose, tap to confirm.** The knob can't be pressed, so the two gestures are separate. A Request always opens with no option chosen: until the knob turns by at least one detent, no tap can approve anything.
3. **Long text sits on the equator.** A circle is wide in the middle and narrow at the top and bottom. Commands, questions and the option button are in the central band. Only short labels are in the two caps.
4. **What you are reading doesn't move by itself.** A request that arrives while another one is open joins the queue and announces itself. The page stays where it is.
5. **You don't approve what you haven't seen.** If a command doesn't fit on the screen, the options that allow it stay locked until you have read it all.

One more rule applies everywhere: **color is never the only signal**. Every state also has a position, a shape, a word or a movement.

## 2. The circle: measurements and zones

The display is a circle 466 px across, with its center at (233, 233). It measures 1.75 inches: one millimeter is about 10.5 px. Coordinates are in pixels, with the origin at the top left. Angles start at twelve o'clock and grow clockwise. The vertical position of a text is the center of its line.

| Zone | Radius from the center | Use |
|---|---|---|
| Margin | 227–233 | Always black: it absorbs the edge of the rotary ring. |
| Ring | 211–227 (mean radius 219, thickness 16) | Status or option segments. The segment in focus is 22 thick (205–227, mean radius 216). |
| Touch dead zone | beyond 204 | Contacts that start here are ignored: it is where the fingers brush the glass while they turn the rotary ring. |
| Safe zone | up to 198 | Text and buttons. |

### Usable width at a given height

A line of text or a button must fit in the chord of the safe zone, measured on the edge of the line farthest from the center:

```
width(y) = 2 × √(198² − (y − 233)²)
```

| y (above or below the center) | 48 / 418 | 58 / 408 | 66 / 400 | 80 / 386 | 100 / 366 | 120 / 346 | 140 / 326 | 160 / 306 | 180 / 286 | 200 / 266 | 233 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Usable width (px) | 141 | 185 | 213 | 251 | 293 | 325 | 350 | 368 | 382 | 390 | 396 |

Rules that follow from this:
- a block of text is a rectangle: its width is that of the line farthest from the center;
- in the two caps there is room only for one-line labels, centered;
- text is left-aligned only in two places: a command in the focus block, and the reading window of the Detail.

### The skeleton of a Request

The Request and Question screens use the same seven lines. The Settings use the detent lines, the focus block and the hint in the same positions.

| Line | Center y | Content | Maximum width | Touch area |
|---|---|---|---|---|
| Who | 75 | Type icon (24 px) and project name | 170 for the name | — |
| What | 107 | Type and title, or the request in short form | 276 | — |
| Detent ↺ | 143 | What a counterclockwise detent brings into focus | 280 for the label, 252 with a padlock or a checkbox | 330×40 |
| Focus block | 233 | The text of the request, or the option button (360×132, radius 34) | 360 | 360×140 |
| Detent ↻ | 325 | What a clockwise detent brings into focus | as above | 336×36 |
| Bottom line | 373 | A small button (164×48), or a hint (center y 367) | 264 for the hint | 180×56 |
| Page dots | 413 | One dot for each request in the queue | — | — |

## 3. Colors, fonts and icons

The definitions are in `ui_theme.h` and `ui_theme.c`.

### Colors

The background is solid black (`#000000`): on an AMOLED a black pixel is off. No large surface is colored. Buttons have a very dark fill and a bright border.

| Name | Full | Dimmed | Button fill | Meaning | Contrast of the full color on black |
|---|---|---|---|---|---|
| Amber | `#FFB020` | `#7A540F` | `#2B1E05` | Needs attention; option with a warning | 11.5:1 |
| Blue | `#4DA3FF` | `#2C629C` | — | Working | 8.0:1 |
| Green | `#34D8A0` | `#1A6B4F` | `#0A2A20` | Done; allow; confirm | 11.5:1 |
| Red | `#FF5A4F` | `#963630` | `#2E110F` | Error; decline | 6.8:1 |
| Violet | `#B48CFF` | `#6A54A0` | `#1F1830` | Question and its answers | 8.1:1 |
| Gray | `#8A867E` | `#4A4640` | `#161513` | Cancel; idle; neutral elements | 5.8:1 |

| Text and lines | Color | Contrast | Use |
|---|---|---|---|
| Primary | `#F5F2EC` | 18.8:1 | What you read: commands, questions, button labels |
| Secondary | `#B4AFA6` | 9.6:1 | Titles, descriptions, detent lines |
| Tertiary | `#7C7870` | 4.8:1 | Hints and counters |
| Line | `#4A4640` | — | Borders of inactive buttons, dashed rings |
| Track | `#2A2826` | — | Thin lines and empty tracks of the ring; never text |

- The dimmed colors are for the segments not in focus and for the dimmed screen. Their contrast is about 3:1 (2.2:1 for gray): enough for a shape, not for small text. They are fixed colors, not opacities.
- The green leans toward mint and the red toward coral, so that people who confuse red and green can tell them apart. Allowing, a warning and declining also have different icons.
- In the Dial, approvals and questions are both amber: both need you. Violet appears in the screens of a question and in the toast that announces one.

### Fonts

| Family | Use | Why | License |
|---|---|---|---|
| **Barlow Semi Condensed** | Text | Narrow, so more characters fit on a line at the same height; open shapes | OFL 1.1 |
| **Inconsolata** | Commands and paths | Monospaced, with characters half the font size wide: 28 on a line of 336 px at 24 px | OFL 1.1 |

| Font | Weight | Size (px) | Line height | Use |
|---|---|---|---|---|
| Barlow Semi Condensed | SemiBold 600 | 20 | 24 | Uppercase labels, with 2 px of letter spacing; counters |
| | SemiBold 600 | 24 | 30 | Project name in a Request; numbers of the counts |
| | SemiBold 600 | 32 | 40 | Button labels, titles, short questions |
| | Medium 500 | 22 | 27 | Hints, descriptions, toasts |
| | Medium 500 | 24 | 30 | Detent lines, secondary text, Detail |
| | Medium 500 | 28 | 34 | Questions, thread titles |
| | Medium 500 | 108 | — | Time: only `0`–`9` and `:` |
| | SemiBold 600 | 150 | — | Large numbers: only `0`–`9` |
| Inconsolata | Medium 500 | 24 | 30 | Long commands, paths, "What" line, Detail |
| | Medium 500 | 32 | 40 | Short commands, file names |

- **Minimum sizes.** No text is below 20 px (1.9 mm). What you need in order to decide (command, question, option label) is at least 24 px (2.3 mm). What must be caught from a distance is a color or a digit of at least 108 px.
- **Characters included.** From `0x20` to `0x7E`, from `0xA0` to `0xFF`, and `– — ‘ ’ “ ” • … − ← ↑ → ↓ ⏎`. The arrows and `⏎` come from the icon set.
- **Missing characters.** `CONFIG_LV_USE_FONT_PLACEHOLDER` is on: a character that can't be drawn appears as an empty rectangle. In a command to approve, a gap must be visible.
- **Generated files.** The fonts are in `firmware/main/ui/fonts/`, at 4 bits per pixel. `tools/fonts/build.mjs` generates them: don't edit them by hand.

### Icons

The icons come from [Lucide](https://lucide.dev) (license in `firmware/main/ui/fonts/LICENSES.txt`). They are characters of four fonts, at 20, 24, 30 and 52 px, so they take the color of the text. `ui_icons.h` gives them a name.

| Use | Lucide icons |
|---|---|
| Type of request | `terminal`, `pencil`, `eye`, `shield`, `plug`, `circle-question-mark` |
| Options | `check`, `x`, `triangle-alert`, `lock`, `square`, `square-check` |
| Directions | `rotate-cw`, `rotate-ccw`, `chevron-up` |
| States and errors | `moon`, `volume-x`, `monitor`, `wifi-off`, `unlink`, `plug`, `lock`, `triangle-alert` |
| Settings | `sliders-horizontal`, `volume-2`, `sun`, `clock`, `moon`, `info` |
| Toasts | `plus`, `triangle-alert`, `monitor`, `check` |

## 4. Navigation and states

### The map

```
                   Settings  →  a value, About
                      ↑  side button, or swipe up
   Dial    ⇄    Request 1    ⇄    Request 2    ⇄  …      swipe left to go forward, right to go back
    ↓                 ↑  swipe up, or tap on the text
 Thread            Detail
```

- Horizontally there is a strip of pages: the Dial, then the pending requests, oldest first, in the order in which the bridge sends them.
- Vertically there is depth: the Detail of a request, the Settings from the Dial.
- Swiping right goes back one step. Swiping down closes the Thread, the Settings and, with the text at the top, the Detail.
- The side button goes to the Dial. There are two exceptions: from the Detail it goes back to the request, and while a value is being adjusted it cancels and goes back to the Settings.

### The states

```mermaid
stateDiagram-v2
    [*] --> Startup
    Startup --> Dial: first state received
    Startup --> Disconnected: no state after 12 s, or setup needed
    Disconnected --> Dial: connection restored
    Dial --> Disconnected: connection lost for 5 s
    Dial --> Request: tap, swipe left, new request
    Dial --> Thread: tap with an agent selected
    Dial --> Settings: side button, swipe up
    Request --> Dial: side button, swipe right, 30 s idle, last one postponed
    Request --> Detail: swipe up, tap on the text
    Request --> Outcome: sent, or answered elsewhere
    Detail --> Request: swipe right or down, side button, tap at the end
    Detail --> Outcome: answered elsewhere
    Detail --> Dial: 60 s idle
    Outcome --> Request: another request is waiting
    Outcome --> Dial: no other request
    Thread --> Dial: Seen, swipe right or down, side button, 20 s idle
    Thread --> Outcome: Stop accepted
    Settings --> Dial: side button, swipe right or down, 20 s idle
    Settings --> Adjusting: tap on the button
    Adjusting --> Settings: tap saves, side button or swipe cancels
    Settings --> About: tap on the button
    About --> Settings: tap, swipe right or down
    About --> Dial: side button, 20 s idle
    state Request {
        [*] --> Rest
        Rest --> Choosing: one detent
        Choosing --> Rest: full turn, or 12 s without input
        Choosing --> Holding: finger on an option that needs a long press
        Holding --> Choosing: finger lifted or moved before 1.2 s
        Holding --> Submitting: 1.2 s completed
        Choosing --> Submitting: tap on the button
        Submitting --> Choosing: not sent, or no confirmation
        Submitting --> Rest: the request has changed
        Submitting --> [*]: accepted, or already answered
    }
```

Startup and Disconnected are what the Dial shows when there is no usable connection. The Settings can be opened from there too.

Two more states are independent of these:
- the screen is **active**, **dimmed** or **off** (see [Dimmed screen](#59-dimmed-screen));
- the alerts are normal or silent (see [Silence](#silence)).

### The transitions

| From | Event | To | Effect |
|---|---|---|---|
| Dial (overview) | Detent | Dial (selection) | The first segment (↻) or the last one (↺) is selected. |
| Dial (selection) | 6 s without input | Dial (overview) | — |
| Dial (overview) | Tap, with someone waiting | Oldest request, at rest | Postponed requests are skipped, unless they all are. |
| Dial (selection) | Tap | That agent's request, or Thread | If the agent is waiting but there is no request to open: toast "Use the computer". |
| Dial | Swipe ← | Oldest request | With an empty queue: "Wall" pulse. |
| Request (at rest) | Detent ↻ / ↺ | Request (choosing) | The first / the last option comes into focus. |
| Request (choosing) | Detent | Request (choosing, or at rest) | The turn is circular: rest, option 1 … option N, rest. |
| Request (choosing) | 12 s without input | Request (at rest) | The choice disarms by itself. |
| Request | Swipe ← / → | Next / previous request | From the first one, → goes to the Dial. After the last one, ← gives the "Wall" pulse. |
| Request | "Later" | Next request, or Dial | The request is postponed by 15 minutes. |
| Request | 30 s without input (20 s if it opened by itself) | Dial | The request stays pending. The screen dims. |
| Submitting | Accepted | "Sent" for 0.7 s, then the oldest request that is neither postponed nor answered, or the Dial | — |
| Submitting | Refused, or no reply | Request (choosing), same option | A toast says why (see [Outcomes](#56-outcomes)). |
| Request, Detail | The request changes text or options | Request, at rest | Toast "Changed: read again". What had been read and chosen no longer counts. In read-only the page only updates. |
| Request, Detail | The request disappears and its thread stays | "Already answered" for 1.5 s, then as after "Sent" | — |
| Request, Detail | The request and its thread disappear together | Dial | No outcome: nothing says that it was answered. |
| Request, Detail, Thread | Connection lost for 5 s | Dial | Without the bridge nothing can be answered. |

### When a request arrives

| Where the knob is | What happens |
|---|---|
| Dial, last input at least 10 s earlier; or screen dimmed or off | Full alert. The screen turns on and shows the request, at rest, for 20 s. |
| Dial, in use | "Queued" alert and toast. The Dial stays. |
| Another request | "Queued" alert, toast and one more dot. The page and the choice don't move. |
| Detail | "Queued" alert, without the toast. |
| Long press or submission in progress | The alert waits until it is over. |
| Thread, Settings | Full alert and toast. The screen stays. |
| Adjusting, About, an outcome | Full alert. These screens don't show the toast. |
| Any, with the alerts silent | Only the ring and the numbers update. |

A page that appears by itself is always at rest. For 700 ms it ignores taps, and detents don't choose: a finger already on its way can't hit anything.

## 5. Screens

### 5.1 Dial

| <img src="images/dial-waiting.png" width="220" alt="Dial with the number of agents waiting and the oldest request"> | <img src="images/dial-quiet.png" width="220" alt="Dial with the date, the time and the counts"> | <img src="images/dial-selection.png" width="220" alt="Dial with one agent selected on the ring"> |
|---|---|---|
| Someone needs you | Nobody needs you | The knob browses the agents |

**Ring.** One segment for each open thread, starting at twelve o'clock and going clockwise. First come the threads with something to say, in the order in which the bridge sends them (waiting, error, done, working). The idle ones come last.

| Status | Color | Segment |
|---|---|---|
| `waiting` | Amber | Breathes between the dimmed and the full color, with a period of 2.4 s |
| `error` | Red | Still |
| `done` with `unread` | Green | Still |
| `running` | Blue | Still |
| `idle`, `done` without `unread`, or marked as seen on the knob | Gray, dimmed | Still, 5 px thick |

- The segments are equal: each one takes up 360°/n and is inset by 3.4° at each end. With the rounded ends, a gap of about 10 px remains.
- Up to 12 segments are drawn. With more threads the twelfth is gray and stands for all the others.
- With no threads, a 2 px line in the Track color remains.

**Center, overview.**

| Situation | Top | Center | Below |
|---|---|---|---|
| At least one agent is waiting | y 104: "NEEDS YOU" or "NEED YOU", amber | y 208: number of waiting threads, 150 px, amber | y 298: type icon and project of the oldest request. y 334: the request on one line. y 368: how long ago it arrived ("2 min ago") |
| Nobody is waiting | y 112: date (`THU 24 DEC`), tertiary | y 216: time, 108 px | y 310: the counts other than zero, with the number in the status color ("1 error · 3 working · 1 done · 2 idle"). With no threads: "No agents" |

- If an agent is waiting but the bridge has sent no request, the lines below show its project and "Answer on the computer".
- With sample data (`source: demo`) the label at the top is "DEMO", in amber.
- If the time isn't known, the most important count takes its place, and the "ago" texts don't appear.
- With the volume at zero, a crossed-out speaker appears at y 400.

**Center, selection.** The selected segment becomes 22 px thick, the others dim, and an inner triangle points to it (tip at radius 200).

| y | Content | Font |
|---|---|---|
| 100 | Status in its own color: "NEEDS YOU", "ERROR", "DONE", "WORKING", "IDLE" | 20 SemiBold |
| 152 | Project | 32 SemiBold |
| 216 (center of two lines) | Thread title, two lines at most | 28, secondary |
| 284 | Agent, program it comes from if the bridge says so, time in this status: "Claude · T3 · 12 min ago". If the line doesn't fit, the agent's name is shortened | 22, tertiary |
| 340 | "Tap to open" if it is waiting, otherwise "Tap for details" | 22, tertiary |
| 384 | Position ("4 of 5") | 20 SemiBold, tertiary |

### 5.2 Request: the common part

A request is **one turn with N + 1 positions**: rest, at twelve o'clock, where you read; then the N options. The focus block shows the current position. The two detent lines show its neighbors.

**Options ring.** N equal segments of 360°/N, with the first option to the right of twelve o'clock. Each end is inset by 3.4°. The two ends at twelve o'clock are inset by 7°, to leave room for the rest dot (radius 5 px, primary at rest, tertiary while choosing). At rest all the segments are dimmed. While choosing, the one in focus has its full color and is 22 px thick.

| Option | Color | Icon | Confirmation |
|---|---|---|---|
| `accept`, `acceptForSession` | Green | Check mark | Tap |
| `acceptAlways`, and any option with a `warning` | Amber, dashed segment when not in focus (3° on, 2° off) | Triangle | Long press |
| `decline` | Red | Cross | Tap |
| `cancel` | Gray | Cross | Tap |
| Answer to a question | Violet | Checkbox, only in a multiple choice | Tap |
| "Confirm", "Submit answers" | Green; "Confirm" is gray while answers are missing | Check mark | Tap |
| "Start over" | Gray | Counterclockwise arrow | Tap |

If a question has a truncated text, the gesture that sends its answer is a long press.

| Options | Ring |
|---|---|
| 0 | Only the rest dot. A detent gives the "Wall" pulse. |
| 1 | One almost complete segment. Both directions lead to the same option. |
| 2 | Two halves: the first on the right, the second on the left. |
| 3 | Three arcs of 120° |
| 4–8 | Arcs from 90° to 45°. 8 is the maximum the bridge sends. |
| Multiple choice | The answers plus "Confirm", last in the turn: at most 9 arcs of 40° |

The order is the one received: the knob doesn't reorder options. When the program puts approving first and declining last, one detent to the right leads to "Approve" and one to the left leads to "Decline".

### 5.3 Request: approvals

| <img src="images/request-rest.png" width="220" alt="A command to approve, at rest"> | <img src="images/choice-approve.png" width="220" alt="The Approve option in focus"> | <img src="images/choice-decline.png" width="220" alt="The Decline option in focus"> | <img src="images/file-edit.png" width="220" alt="A file edit with a long path"> |
|---|---|---|---|
| At rest: you read | One detent to the right | One detent to the left | File edit with a long path |

**At rest:**

| Line | Content |
|---|---|
| Who | Type icon, amber, and project. |
| What | Type in amber uppercase, a dot, thread title. |
| Detent ↺ | Rotation icon in the color of the last option, and its label. |
| Focus block | The text of the request (table below). A tap here opens the Detail. |
| Detent ↻ | The same, for the first option. |
| Above the bottom line | Only if the request can't be answered from the knob, has no options, and the bridge says which program it comes from: computer icon and "Answer in" with the name of the program (y 322). |
| Bottom line | "Later". If there is more text than what is visible, "Read all" takes its place, in amber. |
| Page dots | If there are at least two requests: one dot each, 16 px apart, white for the current page. Beyond eight requests, "3 / 12" takes their place. |

In the detent lines an amber padlock marks an option that is locked.

| `kind` | Icon | Word | In the focus block |
|---|---|---|---|
| `command` | `terminal` | COMMAND | The command (`detail`, or `summary` if it is missing), in Inconsolata, with the amber `$` prompt outside the block |
| `file-change` | `pencil` | EDIT | The path in `summary`: folder above, file name below in larger type |
| `file-read` | `eye` | READ | As above |
| `permission` | `shield` | PERMISSION | `detail`, or `summary` if it is missing |
| `mcp-elicitation` | `plug` | MCP | As above |
| Any other, `unknown` included | `shield` | REQUEST | As above |

If the agent gives no text, a sentence takes its place: "Run a command", "Edit a file", "Read a file", "Grant a permission", "Answer an MCP tool", "Approval needed". For `unknown` it is "Needs your answer". A file request whose `summary` is not a path, or has spaces in it, is shown as normal text.

**Choosing:**

| Line | Content |
|---|---|
| Who | Unchanged. |
| What | The request on one line, so that it stays in view: for a command, its first line in Inconsolata. |
| Detent ↺ / ↻ | The two neighboring positions. Next to the first and the last option there is "Request", the return to rest. |
| Focus block | The button: fill and border of the option's color, icon and label. The label is the one the program sends. The standard options without one are "Approve", "Always allow this session", "Always allow", "Decline" and "Cancel". Below it, the `warning` if there is one. |
| Bottom line | What the next gesture does (table below). |

| Situation | Bottom line |
|---|---|
| The option takes a tap | "Tap to confirm" |
| The option takes a long press | "Hold to confirm", then "Keep holding…" |
| The option is locked until the text is read | "Tap to read it all" |
| The option can be approved only on the computer | "Approve on the computer" |
| The finger stayed too long on an option that takes a tap | "Just tap once", for 3 s |
| The last attempt had no effect | "Tap to try again" |

| <img src="images/choice-warning.png" width="220" alt="An option with a warning in focus"> | <img src="images/choice-warning-held.png" width="220" alt="Long press in progress, with the arc around the edge"> |
|---|---|
| Option with a warning | Long press in progress |

**Long press.** The button has a 3 px amber border. While you hold, an amber arc 22 px thick covers the ring: it starts at twelve o'clock and goes around the edge in 1.2 s. The fill of the button gets lighter. If the finger lifts, or moves by 24 px, the arc goes back in 200 ms and nothing is sent.

| <img src="images/request-long.png" width="220" alt="A command that doesn't fit, with the Read all button"> | <img src="images/choice-locked.png" width="220" alt="The Approve option, locked"> | <img src="images/choice-read-only.png" width="220" alt="An option of a read-only request"> |
|---|---|---|
| The command doesn't fit | Locked option | Read-only request |

**Locked options.** Only the options that allow something can be locked. Declining and canceling are always possible.

| Case | Options that allow |
|---|---|
| The text fits on the screen | Unlocked. |
| The text doesn't fit, for any type of request | Locked until the end of the Detail is reached: "Read it all to unlock". A tap on the button opens the Detail. They stay unlocked until the request changes. |
| The label or the warning of an option doesn't fit in the button | The same, for that option. |
| File request: the path fits, but `detail` says more | Unlocked. "Read all" says that there is more. |
| The agent gives no text, or the bridge has cut one (`truncated`) | They can't be confirmed from the knob: "Incomplete text". |

**Read-only.** A request is read-only if the bridge marks it `readOnly`, if it has no `revision`, if its options are missing or ambiguous, or if its program isn't responding. The ring is an outline 2 px thick. The button has a gray border and no fill, and the screen says "Answer on the computer". The options can be browsed but not confirmed: a tap gives the "Wall" pulse. "Later" and the Detail still work.

### 5.4 Question

| <img src="images/question-rest.png" width="220" alt="A question, at rest"> | <img src="images/question-choice.png" width="220" alt="An answer in focus"> | <img src="images/multiple-choice.png" width="220" alt="Multiple choice with two answers checked"> | <img src="images/multiple-confirm.png" width="220" alt="Confirm position of a multiple choice"> |
|---|---|---|---|
| At rest | One answer | Multiple choice | "Confirm" |

The skeleton is the same as for approvals, in violet.

- **At rest.** What line: "QUESTION", a dot and the `header`. In the focus block, the `question`.
- **Choosing.** What line: the beginning of the question. In the button, the label of the answer and, below it, its `description`.
- **One question, one answer.** The tap on the button sends right away.
- **Multiple choice.** The tap on the button checks or unchecks the answer and sends nothing. The checked answers have a filled checkbox, and their segments stay lit. The bottom line says "Tap to check · 2 selected". The last position in the turn is "Confirm", one detent to the left of rest: it lists the checked answers, and a tap sends them or moves on to the next question. With fewer answers than `minSelections` it is gray and says "Choose at least 1".
- **Several questions in the same request.** They are answered one at a time: the What line becomes "QUESTION 2/3 · header". Each confirmed answer leads to the next question, at rest. Swiping right goes back to the previous one.
- **Summary.** After the last question, the focus block lists one line per question ("header: answer"). One detent to the right leads to "Submit answers", one to the left to "Start over". Nothing is sent before "Submit answers".
- **Free-form answers.** The knob can't write text. A question without options is read-only.

| <img src="images/question-summary.png" width="220" alt="Submit answers, after several questions"> |
|---|
| Sending the answers to several questions |

### 5.5 Detail

| <img src="images/detail.png" width="220" alt="The whole command in the reading window"> | <img src="images/detail-end.png" width="220" alt="The end of the Detail, with the options"> |
|---|---|
| The whole text | The end: the options are unlocked |

| Element | Position | Notes |
|---|---|---|
| Header | y 79: icon and type. y 109: project and thread title (22 px, secondary) | Fixed. |
| Reading window | x 69–393, y 128–338 | 324×210: seven lines of 27 monospaced characters at 24 px. |
| Fades | 30 px at the top and bottom of the window | Gradients from black to transparent: they say that the text continues. |
| Scroll bar | Arc from 50° to 130°, radius 222, thickness 6 | Turning clockwise moves the thumb down. |
| Lock | y 364 | "Approve unlocks at the end" (amber, with a padlock) if reading unlocks some options. At the end, "All read" (green). |
| Position | y 398 | "line 5 of 13". At the end, "Tap to go back". |

Content, in order:
1. the whole text: `detail` (or `summary`) for approvals. For file requests the path always comes first. For questions, each `question` with its answers;
2. the agent's `reason`, if there is one;
3. the "OPTIONS" section: icon, whole label and, below it, the whole warning or description;
4. with `truncated`: "The text continues on the computer", in amber.

- The knob scrolls by 60 px per detent, two lines. If less than 167 ms have passed since the previous detent, by 120 px. At the beginning and at the end of the text there is the "Wall" pulse. The text can also be dragged with a finger.
- The text doesn't move when a new state arrives. If the request itself changes, the Detail closes.
- At the end of the text a tap goes back to the request, at rest. For 700 ms further taps don't count.

### 5.6 Outcomes

| <img src="images/outcome-sent.png" width="220" alt="Answer sent"> | <img src="images/outcome-already-answered.png" width="220" alt="Request already answered on another device"> | <img src="images/outcome-not-sent.png" width="220" alt="Answer not sent, with the option still in focus"> | <img src="images/outcome-no-confirmation.png" width="220" alt="No confirmation, with the option still in focus"> |
|---|---|---|---|
| Sent | Already answered | Not sent | No confirmation |

**Submitting.** The button says "Submitting…" and the segment in focus breathes. Knob and touch are ignored. The side button goes to the Dial, and the outcome then arrives as a toast or a vibration. A new state that arrives in the meantime is applied after the outcome.

| Outcome | When | What appears |
|---|---|---|
| Sent | `result` with `ok: true` | The ring closes in the option's color in 250 ms. In the center: check mark, chosen label, project, "SENT". It lasts 0.7 s. |
| Already answered | `code: resolved`, or the request disappears from the state while its thread stays | Thin gray ring, computer icon, "Already answered". It lasts 1.5 s. "on another device" is missing if an answer sent from the knob may have closed the request. |
| Changed | `code: changed` | Back to rest, with the toast "Changed: read again". |
| Program not responding | `code: offline` | Toast "Not sent: T3 is off", with the name sent by the bridge. If the name is missing or too long to fit, "Not sent: try again". |
| Read-only | `code: read_only` | Toast "Read only". From then on the request is read-only. |
| Not sent | Any other code, or no connection at the time of the tap | Toast "Not sent: try again". |
| No confirmation | No `result` within 5 s, or connection lost while submitting | Toast "No confirmation": the answer may have been sent. |

- After "Not sent" and "No confirmation" the same option stays in focus. Trying again is the same gesture, long press included. The knob never repeats an answer by itself.
- If the request disappears during the wait and its thread stays, the wait for `result` becomes 1 s, then the outcome is "Already answered".
- After "No confirmation" a late `ok: true` still counts: the request closes with "Sent", or with "Already answered" if a different answer is being submitted.

| <img src="images/queued.png" width="220" alt="A toast announces a new question over an open request"> |
|---|
| A toast: another request joins the queue |

**Toast.** A 244×44 capsule centered at y 86, with a 2 px border in the color of the event, an icon and a text of at most 196 px. It lasts 3 s. In the Request, Thread and Settings screens it takes the place of the lines at the top. On the Dial it is drawn over them. Outside a Request, a tap on it opens the request it is about. In a Request it takes no taps, so that it can't be confused with a confirmation.

| Text | Color | When |
|---|---|---|
| "petstore · approval", "webapp · question" | Amber, violet | A request joins the queue |
| "Changed: read again" | Amber | The request on the screen has changed |
| "Not sent: …", "No confirmation", "Read only" | Red | Outcome of an answer or of a "Stop" |
| "Already answered" | Gray | The outcome arrives when the request is no longer on the screen |
| "Use the computer" | Amber | Tap on an agent that is waiting without a request |
| "Nothing to stop" | Green | "Stop" arrived when the work was already over |
| "It moved on: check it" | Red | "Stop" named a run that is no longer the current one |

### 5.7 Thread

| <img src="images/thread-done.png" width="220" alt="A finished thread, with the Seen button"> | <img src="images/thread-working.png" width="220" alt="A working thread, with the Stop button"> |
|---|---|
| Finished | Working |

It opens from the Dial with a tap, when the selected agent isn't waiting.

| y | Content |
|---|---|
| 79 | Icon and status, in the status color |
| 114 | Project (32 SemiBold) |
| 176 (center of two lines) | Title (28, secondary) |
| 240 | Agent, program, and how long the last turn took ("12 min"). If that isn't known, or the thread is idle, how long it has been in this status |
| 296 (center of two lines) | Text of the error, or last message from the agent (22 px), if the bridge sends it |
| 373 | "Seen" for a thread that is done or in error. "Stop" for one that is working, if the bridge sends its `stopId`; below it, at y 411, "press and hold" |

- The ring is a full circle in the dimmed status color, thin for an idle thread.
- **"Seen"** makes the thread idle on the knob, until its status changes. The bridge isn't told.
- **"Stop"** takes a long press, with the same arc as the options with a warning. Then the button says "Stopping…". If the bridge accepts, the "Sent" outcome appears. If the run ends, or another one starts, while the finger is on the button, nothing is sent.

### 5.8 Settings

| <img src="images/settings.png" width="220" alt="The Volume item in focus"> | <img src="images/volume.png" width="220" alt="The volume being adjusted"> |
|---|---|
| The items | Adjusting a value |

The ring has one segment for each item, white for the one in focus. The knob scrolls through them, and a tap on the button opens the one in focus. The Settings open on Volume.

| Item | Values | Default |
|---|---|---|
| Do not disturb | off · 1 hour · until morning · on | off |
| Volume | 0–5 | 3 |
| Brightness | 1–5 (20, 40, 60, 80, 100%) | 4 |
| Always on | off · on | on |
| Quiet hours | off · on | off |
| Quiet from, Quiet until | two items, in steps of 30 minutes; after 23:30 comes 00:00 | 22:00 and 07:00 |
| About | Wi-Fi network, address, name of the bridge, firmware version | — |

**Adjusting.** The ring becomes a gauge: a 270° arc, from 225° to 135° through twelve o'clock, filled in proportion to the value. In the center there is the value: a number at 150 px, a time at 108 px, or a word at 32 px. A detent changes it. The volume plays a test note and the brightness changes at once; the other values apply on confirmation. A tap anywhere confirms. The side button, a swipe right or down, or 20 s without input cancel.

The values are saved in the board's memory (NVS), except Do not disturb, which is off after a restart. Wi-Fi and the bridge key are not here: `tools/provision.py` sets them over USB.

### 5.9 Dimmed screen

| <img src="images/always-on-waiting.png" width="220" alt="Dimmed screen with the number of agents waiting"> | <img src="images/always-on-quiet.png" width="220" alt="Dimmed screen with the time"> |
|---|---|
| Someone is waiting | Nobody is waiting |

After 20 s without input (30 in a Request, 60 in the Detail) the knob returns to the Dial. With "Always on" the screen goes to 10% brightness and shows only:
- a thin ring (4 px at radius 224) with the same segments as the Dial: full amber for those waiting, dimmed colors for the others;
- the number of waiting agents, at 150 px in dimmed amber, with the time below it; or, with nobody waiting, only the time, at 108 px in `#6E6A63`.

Rules that protect the pixels:
- there are no animations: the screen redraws when the state changes and once a minute;
- every minute the drawing moves by 4 px, over nine positions, and the start of the ring rotates by 2°, between −6° and +6°;
- after 10 minutes with no agent other than the idle ones, the screen turns off. It returns when an agent has something to say, or at any input;
- with "Always on" off, the screen turns off instead of dimming.

## 6. Long texts

A text takes the largest size at which it fits in full. If it doesn't fit even at the smallest, it is cut in a visible way, with `…`, and the rest is in the Detail. `ui_text.c` measures, wraps and cuts.

| Text | Steps (size × lines) | If it doesn't fit |
|---|---|---|
| Command | 32 px × 3 lines of 20 characters; then 24 px × 4 lines of 28 | `…` at the end of the fourth line; "Read all"; options that allow it locked |
| Question, text of a permission or of another request | 348 px wide: 32 SemiBold × 3 lines; then 28 × 4; then 24 × 4 | As above. The answers to a question are never locked |
| Path | Folder at 24 px and file name at 32 px, one line each; then the whole path at 24 px × 4 lines | As above. In read-only it stays on two lines: whole folders are removed from the middle (`~/projects/…/identity/`) |
| Option label | 32 SemiBold × 1 line; then 24 × 3 lines, or × 2 with a warning or a description | `…` at the end; whole in the Detail |
| Warning, description | 22 px × 2 lines, or × 1 if the label is at 24 px | `…` at the end; whole in the Detail |
| Detent lines, project, "What" line | One line | `…` at the end |
| Detail | 24 px, seven visible lines | Scrolls |

- **Commands.** The lines are left-aligned and the block is centered. The `$` prompt sits outside, to the left of the first line. A line break inside the command is shown as `⏎` and a real line break. A tab becomes two spaces.
- **How much fits.** A command of up to about 60 characters is shown large. Up to about 110 it fits in full at the smaller size.
- **Where a line wraps.** After a space, or after one of the characters `, . ; : - _ / = & | ) ] }` (`CONFIG_LV_TXT_BREAK_CHARS`); only as a last resort in the middle of a word. If the line would end inside a word and there is a space in its second half, it wraps at the space.
- **Invisible characters.** The bridge sends them as `<U+202E>`. In the texts to read they are shown like that, in amber.
- **No moving text.** No text scrolls on its own: it can't be read while turning the knob.

## 7. Inputs

### Full map

| Input | Dial | Request, at rest | Request, choosing | Detail | Thread | Settings |
|---|---|---|---|---|---|---|
| **Knob ↻** | Next segment | First option | Next option; after the last one, rest | Scrolls down | — | Next item; adjusting, value + 1 |
| **Knob ↺** | Previous segment | Last option | Previous option; before the first one, rest | Scrolls up | — | Previous item; adjusting, value − 1 |
| **Tap** | Oldest request, or the selected agent | Text: Detail. Detent lines: same as a detent. "Later", "Read all" | Button: confirms, if the option takes a tap. Detent lines: same as a detent | At the end of the text: back to the request | "Seen" | Button: opens the item. Detent lines: same as a detent. Adjusting: confirms |
| **Long press, 1.2 s** | — | — | Button: confirms an option that needs it | — | "Stop" | — |
| **Swipe ←** | Oldest request | Next request | Next request | — | — | — |
| **Swipe →** | — | Previous page | Previous page | Back to the request | Dial | Back |
| **Swipe ↑** | Settings | Detail | Detail | Scrolls | — | — |
| **Swipe ↓** | — | — | — | Scrolls; with the text at the top, closes | Dial | Back |
| **Side button** | Settings | Dial | Dial | Back to the request | Dial | Dial; adjusting, cancels |
| **Side button, 1.5 s** | Turns Do not disturb on or off, from any screen | | | | | |

The side button is PWR, the only one that can be reached with the case closed. BOOT, in a pinhole, does the same things. If PWR stays pressed for 6 s, the power chip turns the board off, without the firmware ([hardware.md](hardware.md)).

With the screen dimmed or off:

| Input | Effect |
|---|---|
| First tap | Only turns the screen on. The contact is consumed, release included. |
| Detent | Turns the screen on and acts at once: a detent can't confirm anything. |
| Side button | Turns the screen on and acts. |
| Lift or nudge | Turns the screen on for 10 s, except during Quiet hours. |

### Gestures with the board

`imu.c` reads the accelerometer every 40 ms, in the axes of the screen: Z is +1 g at rest on the table. `motion.c` recognizes the gestures and holds all the thresholds.

| Gesture | How it is recognized | Effect |
|---|---|---|
| Face down | Z below −0.7 g for 1.5 s | Alerts silent, screen off, taps and detents ignored. |
| Turned back over | Z above −0.5 g for 0.2 s | The screen turns on for 10 s. |
| Lifted or nudged | More than 0.15 g away from the rest position, which is a running average | Turns a dimmed or dark screen on. |

A nudge doesn't count while the motor is vibrating and for 300 ms afterwards, nor within 1 s of the previous one. Upside down on a flat surface the board reads about −0.88 g.

### Protection from accidental taps

1. **Arming with the knob.** An answer can be confirmed only after at least one detent on that page. A tap alone, a sleeve or an object resting on the glass approve nothing.
2. **The choice expires.** After 12 s without input the option in focus goes back to rest.
3. **While you turn, touch is suspended.** Every detent cancels the contact in progress and disables touch for 250 ms.
4. **Dead zone on the edge.** Contacts that start beyond radius 204 are ignored.
5. **Appearance guard.** For 700 ms after a screen change you didn't cause, taps are ignored.
6. **First tap on a dimmed screen.** It turns the screen on and nothing else.
7. **What a tap is.** A contact of 30–700 ms that moves less than 16 px. It counts where it began. A longer one on an option that takes a tap doesn't confirm: the bottom line says "Just tap once".
8. **Several fingers or a palm.** With more than one contact point, everything is ignored until the glass is clear.
9. **Only the button in focus confirms.** Every other element moves the choice or navigates. No swipe confirms anything.
10. **Long press for what carries weight.** Options with a `warning`, `acceptAlways`, answers to a question with a truncated text, and "Stop" take 1.2 continuous seconds, with the finger moving less than 24 px. Two readings of the touch can't be more than 200 ms apart.
11. **Face down,** taps and detents are ignored.
12. **A detent doesn't choose on a text that has just appeared:** for 150 ms after a change you caused, for 700 ms after one you didn't.
13. **A contact counts only where it began.** If what the tap would do changes between touch-down and release, it does nothing. If a reading of the touch fails, the contact ends there, and another can start only after the glass has been clear.

### Timings

| What | Value |
|---|---|
| Inactivity: return to the Dial and dimmed screen | 20 s; in a Request 30 s (20 s if it opened by itself); in the Detail 60 s |
| Inactivity after startup, before the first input | 2 min |
| Screen on after an alert that opens no request, a reminder, or a lift | at least 10 s |
| "In use": time since the last input | less than 10 s |
| Selection in the Dial | 6 s |
| Armed choice | 12 s |
| Appearance guard | 700 ms |
| New text: detents don't choose | 150 ms |
| Touch suspension after a detent | 250 ms |
| Tap | 30–700 ms, less than 16 px |
| Long press | 1,200 ms, less than 24 px |
| Swipe | at least 60 px in less than 400 ms |
| Wait for `result` | 5 s; 1 s if the request has disappeared |
| "Sent" / "Already answered" | 0.7 s / 1.5 s |
| Toast, "Just tap once" | 3 s |
| "Later" | 15 min |
| Tolerance before "Disconnected" | 5 s |
| Startup screen, at most | 12 s |

## 8. Alerts

An alert is a sound and a vibration that start together. `ui.c` decides when, `alerts.c` contains the sequences.

### Events

| Event | Screen | Sound | Vibration |
|---|---|---|---|
| New approval | Turns on for 20 s, on the request | Approval | Approval |
| New question | Turns on for 20 s, on the request | Question | Question |
| An agent is done | Turns on for 10 s, on the Dial | Work done | Work done |
| An agent has an error | Turns on for 10 s, on the Dial | Error | Error |
| New request while the knob is in use | Toast | Queued | Queued |
| Reminder | Turns on for 10 s. If it was dimmed or off, it opens the request | Approval or Question, at 50% | Approval or Question |
| Bridge lost for 30 s | "Can’t reach the bridge", or the reason | Bridge lost | Wall |
| Answer sent | Outcome | — | Confirmation |
| Already answered | Outcome | — | Double pulse |
| Answer not sent, no confirmation | Toast | Not sent | Not sent |

- [When a request arrives](#when-a-request-arrives) says what happens in each screen.
- The alerts of the same moment count as one. The knob waits 150 ms to choose the most important one: approval, question, error, work done, in this order. For the next 1.5 s only something more important plays.

### Sounds

`sound.c` plays sequences of notes at 16 kHz. A note is a sine wave with its upper octave at 25%, 5 ms of attack and a decay to zero over its whole duration. The peak amplitude is 21,000 out of 32,767, just below the point where the codec distorts at volume 100 ([hardware.md](hardware.md)). All the notes belong to the same five-note scale (D, E, F♯, A, B), so the sounds are recognizable as a family. Rising sounds ask for something, falling ones report a problem.

| Sound | Notes: frequency in Hz × duration in ms | Level | Character |
|---|---|---|---|
| Approval | 659 × 150, 880 × 330 | 100% | Two notes rising by a fourth (E5, A5) |
| Question | 880 × 110, 740 × 110, 988 × 340 | 100% | Three notes: it falls and rises again (A5, F♯5, B5) |
| Work done | 1175 × 520 | 80% | A chime (D6) |
| Error | 587 × 150, 440 × 380 | 100% | Two notes falling by a fourth (D5, A4) |
| Queued | 880 × 90 | 40% | A short blip |
| Not sent | 440 × 110, pause of 60, 440 × 200 | 80% | Two equal low beats |
| Bridge lost | 880 × 150, 659 × 330 | 50% | The approval in reverse |
| Volume test note | 880 × 120 | 100% | — |

- The six volume levels, from 0 to 5, are 0, 45, 60, 72, 86 and 100 for the codec: half a decibel per unit.
- No sound goes below 440 Hz: a speaker this small reproduces low notes poorly.
- Detents, choices and confirmations have no sound, only a vibration.

### Vibrations

The patterns alternate milliseconds of on and off, starting with on, as `knob_haptic_play()` takes them. All the pulses last at least 60 ms: shorter ones can hardly be felt. The motor is braked after each pulse, otherwise it keeps spinning by inertia and close pulses merge into a buzz.

| Pattern | Milliseconds | When |
|---|---|---|
| Detent | 60 | Every detent that changes something, at most one every 90 ms; also when an answer is checked or the next question appears |
| Wall | 90 | End of a range, gesture with no effect; bridge lost |
| Double pulse | 70, 90, 70 | Detent onto an option with a warning or a long press; already answered; end of a Detail that unlocks options; Do not disturb turned on with the button |
| Approval | 70, 80, 70 | — |
| Question | 250 | — |
| Work done | 80 | — |
| Error | 80, 90, 80, 90, 80 | — |
| Queued | 70 | — |
| Long press | 75 at 400 ms, 75 at 800 ms, 150 at 1,200 ms | Two light pulses along the way, a strong one on completion |
| Confirmation | 110 | Answer sent |
| Not sent | 120, 100, 120 | — |

### Reminders

| State of the request | How it gets there | Reminders |
|---|---|---|
| New | On arrival | After 3, 8, 18, 33 and 48 minutes. Then only the light |
| Seen | Any input while it is on the screen | Only one, 10 minutes after the last input |
| Postponed | "Later" | None for 15 minutes. Then one at once, and the request is new again |

- Only one reminder plays at a time: the one for the oldest request that is due.
- A reminder due while the alerts are silent or the bridge can't be reached is skipped.
- The amber segment breathes as long as the request is pending, whatever its state.
- These states exist only on the knob: the bridge isn't told.

### Silence

| | Do not disturb | Quiet hours | Face down |
|---|---|---|---|
| Starts | From the Settings, or by holding the side button for 1.5 s | At the chosen time | When the board is laid on its screen |
| Alerts, reminders, bridge lost | None | None | None |
| Screen when idle | As usual, with all the colors dimmed and a moon at the top | Off | Off |
| Knob and touch | Work, with their vibrations | Work, with their vibrations | Ignored |
| Ends | After 1 hour, at 07:00 ("until morning"), or when turned off | At the chosen time | When the board is turned back over |

| <img src="images/do-not-disturb.png" width="220" alt="Dial in Do not disturb"> | <img src="images/quiet-hours.png" width="220" alt="Dial during Quiet hours"> |
|---|---|
| Do not disturb | Quiet hours |

- When the last silence ends and someone is waiting, a single "Approval" alert plays for the oldest request, which counts as new again.
- With the screen on, the Dial says "DO NOT DISTURB" or "QUIET HOURS" at the top. If someone is waiting, the line at y 342 says until when. The ring stays dimmed, and doesn't mark the selected segment.
- Quiet hours depend on the clock, which the bridge sends: until the knob knows the time, they don't start. Without a clock, "until morning" lasts 8 hours.
- After a change, Quiet hours can't change again for 10 minutes: a correction of a few seconds at the edge of the range doesn't end them and start them again. A change made in the Settings applies at once.
- If the two times are equal, the range is empty.

## 9. Connection and errors

| <img src="images/startup.png" width="220" alt="Startup, looking for the Wi-Fi"> | <img src="images/no-wifi.png" width="220" alt="No Wi-Fi"> | <img src="images/bridge-unreachable.png" width="220" alt="The bridge can't be reached"> | <img src="images/not-responding.png" width="220" alt="A program is not responding"> |
|---|---|---|---|
| Startup | No Wi-Fi | Bridge unreachable | A program isn't responding |

Startup shows only its title, what the knob is doing and the firmware version. The others have the same shape: the time (y 92), a 52 px icon (y 150), a title (y 222, 32 SemiBold), a line that says what to do or what the knob is doing (y 264, 22 px) and, further down (y 318 and 346), the last known state. The dashed ring (6 px thick, 4° on, 3.2° off) means that the state of the agents isn't known.

| Situation | How it is recognized | Title | Second line | Ring |
|---|---|---|---|---|
| Startup | No state yet, for at most 12 s | "agent-knob" | "Wi-Fi “name”…", then "Bridge…" | A 75° arc that spins |
| Board not configured | Network settings or key missing | "Setup needed" | "Connect USB and run provision.py" | Dashed |
| The network doesn't start | Error from the Wi-Fi or from the bridge client | "Network error" | "Unplug the device and plug it back in" | Dashed, dimmed red |
| No Wi-Fi | No IP address | "No Wi-Fi" | "Looking for “name” · retrying in 4 s" | Dashed |
| Bridge unreachable | Wi-Fi present, no connection | "Can’t reach the bridge" | Name of the bridge, or "Looking for the bridge", and "retrying in 8 s" | Dashed |
| Key rejected | The TLS handshake fails because the keys differ | "Key rejected" | "Set it up again with provision.py" | Dashed, dimmed red |
| Version mismatch | Close code `4426` | "Version mismatch" | "Update the firmware or the bridge" | Dashed, dimmed red |
| A program isn't responding | `source: offline` | "T3 Code isn’t responding", or "No reply" without a name | "The bridge is on, T3 Code isn’t", or "The bridge is on, the program isn’t" | The last segments, dimmed |
| To be connected | `source: unpaired` | "Connect T3 Code", or "Connect a program" | "in the Agent Knob app on the computer" | Dashed |

- **Tolerance.** A drop shorter than 5 s isn't visible: the last screen stays.
- **Without a connection there is no answering.** The Request, Detail and Thread screens close, and the last state appears only as text ("Last update at 17:31:", "2 waiting").
- **With `source: offline`** the label at the top is the time of the state shown ("STATUS AT 17:31"). The knob still browses the agents, and the requests open in read-only.
- **Alert.** After 30 s without the bridge "Bridge lost" plays, only once, and only if the connection had been up for at least a minute: there may be pending requests you don't know about.
- **Retries.** The knob keeps trying, with a wait that grows from 1 to 30 s, even after "Key rejected" and "Version mismatch".
- **Dimmed screen.** Thin dashed ring and time.

## 10. Animations

Only one thing moves at a time, and it is almost always the ring or the central band. Screens change instantly: there are no fades or transitions of the whole screen.

| Animation | Duration | Curve | Redrawn area |
|---|---|---|---|
| Option or item change, next question: the three central lines slide by 40 px in the direction of the detent | 140 ms | Ease-out | Central band |
| Breathing of a segment (waiting, submitting) | Period 2.4 s, steps of 80 ms | Sine | The rectangle of that segment |
| Long press arc | 1,200 ms | Follows the readings of the touch | The stretch of arc that changes |
| Return of the arc, if interrupted | 200 ms | Ease-in | The stretch of arc that changes |
| "Sent": the ring closes, starting from the chosen option | 250 ms | Ease-out | The ring |
| Scrolling in the Detail | 120 ms per detent | Ease-out | The reading window |
| Startup arc | One turn in 1.2 s | Linear | The ring |

## 11. How it is built

| File (`firmware/main/`) | What it does |
|---|---|
| `ui/ui.c` | The state machine: inputs, navigation, timeouts, alerts, answers. |
| `ui/ui_views.c` | Draws the screens. |
| `ui/ui_ring.c` | Draws the ring, the rest dot, the pointer and the long press arc. |
| `ui/ui_text.c` | Measures, wraps, cuts and places the texts. |
| `ui/ui_touch.c` | Turns the touch readings into taps, swipes and long presses. |
| `ui/ui_strings.h`, `ui/ui_strings_en.c` | All the texts written by the knob. |
| `alerts.c`, `sound.c`, `knob_input.c` | Sounds and vibrations; the knob and the buttons. |
| `motion.c`, `imu.c` | Gestures made with the board. |
| `main.c` | Connects these modules to the board. |

- **One state machine.** `g_ui` holds the whole state. Knob, buttons, accelerometer and network deliver their events to `app_main`, which passes them to `ui.c` with the LVGL lock held. The touch arrives from the LVGL task, which already holds it. An LVGL timer checks timeouts and pending alerts every 80 ms, then redraws if something has changed.
- **Screens.** `ui_views_render()` deletes the content of the current screen and creates it again. The Detail is the exception: while it is open it isn't rebuilt, so the text doesn't move.
- **Ring.** A single full-screen object with its own drawing (`LV_EVENT_DRAW_MAIN`). Each screen fills the list of segments from scratch, and `ui_ring_show()` redraws only if the list has changed. Breathing and long press invalidate only the rectangles that change.
- **Texts.** `ui_text.c` finds the end of each line with `lv_text_get_next_line()`, a private LVGL function, and gives the labels lines that are already cut. This is how the code knows whether a text fits, which decides the locks. Vertical positions are the centers of the lines.
- **Touch.** `read_touch()` in `main.c` wraps the reading function of LVGL and passes every sample to `ui_touch()`. LVGL sees a contact only in the Detail, to drag the text. All the other gestures are recognized in `ui_touch.c`: no screen can forget a protection.
- **Deferred gestures.** A gesture is handled with `lv_async_call()`, right after the reading: changing screen during it would delete objects that LVGL is using.
- **Scenes.** `s_scene` changes every time what a tap would do changes. A gesture that ends in a different scene from the one in which it began is dropped. A change of this kind goes through `set_focus()` or `show()`; one you didn't cause also calls `guard_appearance()`.
- **Answers.** An answer leaves only from `submit()`, called by `press()`, which rechecks read-only, lock, number of answers and type of gesture. A stop leaves only from `submit_stop()`. `bridge_client_respond()` discards an answer if the connection has changed, or if it can't leave within 2 s.
- **Languages.** The screens use `TR(field)` and contain no text of their own. A new language is a new table: `ui_strings.h` explains how. The agents' texts are shown as they arrive.
- **Simulator.** `firmware/sim` runs the interface on the computer. It draws the screens and checks answers, alerts, gestures and texts. The interface doesn't depend on the board: it asks for brightness, volume, saving and sending through `ui_platform_t`.

## 12. Why it works this way

A wrong confirmation runs a command on the computer. Most of these rules exist for that reason.

- **A detent before every confirmation.** Glass gets touched by accident. With the first option already in focus, one stray contact would approve it.
- **A text must be read to the end before allowing it.** The dangerous part of a command can be at the end.
- **The content of a file edit doesn't lock the options.** The path says what is being touched. A whole diff can't be read usefully on a 44 mm screen, and "Read all" says that there is more.
- **A long path becomes smaller instead of being cut.** Seen in full, it can be approved without opening the Detail.
- **A missing or truncated text can't be approved from the knob, whatever its type.** Requests that aren't commands can contain commands too. The bridge rejects these approvals anyway.
- **"No confirmation" is not "Not sent".** Without an outcome, the answer may have reached the program. Saying that it wasn't sent could be false.
- **No answer repeats by itself.** Each attempt is a new gesture, on what is on the screen at that moment.
- **A long press completes only on a real reading of the touch.** The time that passes doesn't prove that the finger is still there: a failed reading can look like a finger that lifts, and no reading like one that stays.
- **A request counts as answered only if its thread stays.** If they disappear together, the program has closed or has been disconnected.
- **New requests open by themselves only if the knob is idle.** In use, a page that changes could receive a tap meant for the previous one.
- **Presses of the side button stay under 2 s.** Held for 6 s, it turns the board off.
- **A nudge doesn't turn the screen on during Quiet hours.** A footstep near the bedside table would be enough.
- **Idle agents stay in the ring.** The ring doesn't empty when nobody is working, and "No agents" means that none is open.
