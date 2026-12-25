# Codex and Claude Code

How the bridge follows the Codex and Claude Code sessions that aren't started by T3 Code, the limits of each connection, how to test them without an account, and why some other programs aren't connected.

## In short

| Program | Connected | Why |
|---|---|---|
| **Codex** | Directly | Its shared service sends the same request to the terminal and to the other clients, with command and choices. The first answer counts |
| **Claude Code** | Directly | `claude agents --json` gives the sessions and their state, the `PermissionRequest` hook gives the exact command and carries the answer. The dialog stays visible in the terminal |
| **Herdr and Herdr TUI** | No | They say that an agent is waiting, not what it is asking, and there is no way to answer |
| **Rex** | No | It receives the state with the same protocol as Herdr (OSC 7501): the same limits |
| **ChatGPT app** | No | It runs a private copy of Codex, with no socket to connect to |

The rule: **talk to whoever handles the request.** For agents started in T3 that is T3, which uses its own copy of Codex. For those started in a terminal it is the agent, whatever the terminal: Codex and Claude Code sessions opened inside Herdr or Rex appear on the knob like any other.

## Why not go through the terminals

- Herdr and Rex know only what the agent writes with OSC 7501: state, type of wait and one optional line of text. The options aren't there, the text can differ from the real command, and Codex doesn't send the line. Herdr TUI looks at the screen and doesn't give even that.
- The protocol is one-way. To answer, the only way left would be to simulate keystrokes: if the dialog changes an instant earlier, the key approves another request. This isn't acceptable for approving commands.
- Their sockets have no separate permissions: whoever connects can write in the terminals and run commands.
- What is lost: agents other than Codex and Claude Code, and those on the other machines connected to Herdr.

## Codex

The bridge is a second client of the shared `app-server`: JSON-RPC over WebSocket, on the Unix socket `$CODEX_HOME/app-server-control/app-server-control.sock` (by default `~/.codex`). It is in `core/Sources/AgentKnobCore/Codex/`. Everything below was verified with the real Codex 0.180.0, in an isolated environment and with a fake model; where needed it was checked again in the source, tag `rust-v0.180.0`.

### The service

- `codex` without options uses the shared service, and if it is off **it turns it on by itself** in a few seconds. The user doesn't have to configure anything. With `--no-daemon` it doesn't, and the session isn't visible.
- **The sessions of the ChatGPT app can't be followed:** the app starts its own `codex app-server`, which talks only to the app through standard input and output, without a socket to connect to. The same goes for the copy started by T3, which however is followed through T3. A Codex hook wouldn't solve this: according to the [documentation](https://learn.chatgpt.com/docs/hooks) Codex waits for it to finish before showing the request, and one in the background (`async`) can't approve, so it would only give an alert.
- It is declared experimental. The types are obtained with `codex app-server generate-ts --experimental --out <folder>`.
- The socket has no permissions: whoever connects can run commands. The bridge sends only the requests in `CodexRequests.swift`.
- **The client name.** The first client to introduce itself after the service turns on gives its name (`originator`) to all the sessions, and the last one appears in the `User-Agent` sent to OpenAI. The bridge introduces itself as `agent-knob`, which is its name. If it is the first, Codex doesn't offer to install the MCP servers required by a skill, because it does so only for OpenAI's programs. Codex exempts only two of its own components from this rule: using their name would mean impersonating them.

### Sessions

- `thread/started`, `thread/status/changed` (`waitingOnApproval`, `waitingOnUserInput`), `thread/closed` and `thread/readState/changed` reach everyone. The rest is read with `thread/loaded/list`, `thread/read` and `thread/turns/list`.
- Requests reach only those who follow the session with `thread/resume` (`excludeTurns: true`), even if they were already open, and with the same id. Before the first message it can fail ("no rollout found").
- **`thread/resume` doesn't change the settings** for the other clients, if it doesn't specify any: model, permissions, folder, effort and mode stay the same. The others only receive a notification with the session's goal, which stays as it is.
- **A followed session stays loaded**, and whoever tries to open it from another service, such as T3's, gets "already has an active writer". After the last client leaves it, it is released in 60 seconds (`thread_unload_delay_secs`). A run in progress keeps it loaded anyway. This is why the bridge follows it only while it is waiting for the user: once the terminal is closed, it is released as if the bridge were not there.

### Requests

- `item/commandExecution/requestApproval` has `command`, `reason`, `cwd` and `availableDecisions`. The terminal doesn't say the folder; the bridge does, if it differs from the session's. The decisions are usually `accept`, `acceptWithExecpolicyAmendment` ("don't ask again for commands that start like this") and `cancel`. The bridge offers the ones it recognizes.
- `item/fileChange/requestApproval` doesn't say what changes: files and lines arrive earlier, in `item/started`, and again to whoever follows the session later. It doesn't list the decisions: they are the terminal's, `accept`, `acceptForSession` and `cancel`.
- `item/tool/requestUserInput` carries the questions with their options, in plan mode.
- After the first answer the others receive `serverRequest/resolved` and the dialog in the terminal closes; a second answer has no effect, and **whoever sent it isn't told**. The bridge derives it from `item/completed`: `declined` if the command was declined.
- A second `thread/resume` sends the still open requests again: it is the reread that the bridge does an instant before answering.
- `turn/interrupt` requires the id of the run: if another one has started in the meantime it returns an error and doesn't stop it.
- If the bridge goes down, the terminal carries on.

**These stay on the computer:** additional permissions (`item/permissions/requestApproval`), requests from MCP servers, access to a network address, commands on another machine, text to type into an open terminal, questions without options or with a secret answer. They are visible, read-only.

Codex's `PermissionRequest` hook isn't used: it runs before the dialog, which would appear in the terminal only after the wait. The request must appear at the same moment in both places.

### Testing it without an account

In a test `CODEX_HOME`, with `HOME` also different from the real one, `config.toml` points to a fake Responses service:

```toml
model = "fake"
model_provider = "fake"
thread_unload_delay_secs = 2
[model_providers.fake]
name = "fake"
base_url = "http://127.0.0.1:18431/v1"
wire_api = "responses"
```

The fake model responds to `POST /v1/responses` with `response.output_item.done` events that contain a `function_call`: `exec_command` with `sandbox_permissions: "require_escalated"` produces a request, an `apply_patch` with `--sandbox read-only` a file change, `request_user_input` in plan mode a question. A socket can't have a path longer than 103 characters.

## Claude Code

The code is in `core/Sources/AgentKnobCore/Claude/` and in `core/Sources/ClaudeHook/`. Everything below was verified with the real Claude Code 2.1.355, in an isolated environment and with a fake model.

### Sessions

- `claude agents --json --all` is the documented way to read them from another program: `pid`, `sessionId`, `name`, `cwd`, `kind`, `status` (`idle`, `busy`, `waiting`) and `waitingFor` ("permission prompt", "input needed"). It uses about 0.08 seconds of CPU time.
- The bridge calls it again when something changes in the `sessions` folder of the configuration, which Claude Code rewrites at every state change. The folder isn't documented, so it counts only as a signal: without it, the bridge rereads every 2 seconds.
- **Sessions started by another program are there too, identical to the others.** T3 uses the Agent SDK, which starts `claude` with `--input-format stream-json`: the bridge recognizes them from that and doesn't show them, otherwise T3's agents would appear twice.
- **Those of the Claude desktop app are shown,** and are answered as in the terminals. The app uses its own copies of Claude Code, in several folders of `~/Library/Application Support/Claude/` (`claude-code`, `claude-code-fixed`): the bridge recognizes them from that path, because the options can be hidden (`--args-from-env`). In any other program, hidden options count as a session driven by another program.
- It doesn't say since when a session has been in a state, whether a run finished or was interrupted, or whether it has already been seen. This is why an idle session is just "Idle" on the knob, without the alert for a finished run.
- **A terminal session can't be stopped from outside.**

### The hook

- `PermissionRequest` receives `session_id`, `tool_name` and `tool_input`, that is, the exact command. The dialog in the terminal appears anyway, at the same time. It also runs for questions (`AskUserQuestion`), and can answer them: `allow` with `updatedInput.answers`.
- `allow` runs it, `deny` declines and the agent continues, `deny` with `interrupt` stops it. In all cases the dialog closes.
- With "No" or Esc in the terminal the hook is terminated; **with "Yes" it keeps waiting**, and only `claude agents` tells. A late decision has no effect.
- If the hook dies or times out, the dialog stays and the answer is given from the terminal. The timeout is 24 hours.
- **For a subagent the dialog opens only when the hook has finished.** Waiting would delay it, so there the hook takes the request to the bridge and exits at once. The request is read on the knob and answered in the terminal.
- The requests of a session arrive one at a time, except those of the tools that Claude Code runs together, such as two `WebFetch`: both hooks start, the terminal shows one dialog at a time. The bridge shows the last one to arrive, then the other. **For the first one answered the confirmation is missing:** the session is still waiting, and there is no way to know whether the decision arrived in time. The knob says "No confirmation".
- `CLAUDE_CODE_ENTRYPOINT` is `cli` for a terminal session, `sdk-ts` for T3, `claude-desktop` for the Claude desktop app. The hook works only with `cli` and `claude-desktop`; in the other cases it exits at once.
- **In the Claude desktop app** the request (`can_use_tool`) is sent together with the hook, without waiting for it. If the hook answers, Claude Code sends the app `control_cancel_request` so that it closes its own; if the app answers, the bridge finds out from `claude agents`. Tested with the app's copy of Claude Code and a test program in the app's place: approval, decline, cancellation and questions.
- Once added to or removed from the settings, it takes effect within a couple of seconds for already open sessions too.
- `permission_suggestions` doesn't match the entries of the dialog ("Yes, and always allow…"): on the knob there are only approve, decline and cancel.

### These stay in the terminal

What a subagent asks, the approval of a plan (the user also chooses how to continue), commands outside the sandbox, rewriting a file that already exists, changes to notebooks, changes where only the line break differs, questions with ambiguous options or with a preview. They are visible, read-only. If a session is waiting and the bridge doesn't know what for, for example because the app was restarted while it was asking, the knob says only "Needs your answer".

### Testing it without an account

With `env -i`, a test `HOME` and `CLAUDE_CONFIG_DIR`, `ANTHROPIC_BASE_URL=http://127.0.0.1:18432`, a fake `ANTHROPIC_AUTH_TOKEN` and `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`. `.claude.json` needs `hasCompletedOnboarding` and, for the working folder, `hasTrustDialogAccepted`. The fake model responds to `POST /v1/messages` with `tool_use` blocks. In the first instants the dialog ignores keystrokes: wait at least half a second. Sessions driven by another program are imitated with `--input-format stream-json --output-format stream-json --verbose --permission-prompt-tool stdio` and `CLAUDE_CODE_ENTRYPOINT=sdk-ts`.
