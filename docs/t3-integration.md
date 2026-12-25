# Integration with T3 Code

The content comes from the source of [pingdotgg/t3code](https://github.com/pingdotgg/t3code). The part on connecting the bridge is verified on the `v0.1.17` tag. The protocol is internal and changes often, so it must be verified against the source before every change to the bridge.

## T3 Code architecture

- **Server:** a Node server exposes a WebSocket with typed RPCs (Effect Schema) and manages the agents through adapters: Claude Code, Codex, OpenCode and any ACP agent.
- **Clients:** web (React), desktop (Electron, which embeds the server) and mobile (React Native). The connection shared by web and mobile is in `packages/client-runtime`.
- **Desktop app:** the server listens only on `127.0.0.1`; the default port is `3773`. Access from another device requires `t3 serve --lan`, Tailscale (`--tailscale-serve`) or T3 Connect.
- **Authentication:**
  - pairing is done with `t3 pair` (single-use link or QR code), which produces a session with limited permissions, for example `orchestration:read` and `orchestration:operate`;
  - clients with a Bearer or DPoP token get a short-lived ticket over HTTP to open the WebSocket;
  - every RPC checks its own permission (`apps/server/src/auth/RpcAuthorization.ts`, `packages/contracts/src/clientRpcPermissions.ts`).
- **Interfaces for third parties:** there is no stable public API. The only documented interface is the MCP endpoint `/mcp` (OAuth PKCE, `docs/user/outside-agents.md`), designed for external agents and not for a remote control.

For these reasons the knob doesn't talk to T3 directly: the bridge does.

## Pending requests: `OrchestrationV2RuntimeRequest`

Defined in `packages/contracts/src/orchestrationV2.ts`. Every thread has a list of requests:

- `id`: `RuntimeRequestId`.
- `kind`: a value of `ProviderRequestKind`, that is `command`, `file-read`, `file-change`, `mcp-elicitation` or `permission`, or else `dynamic_tool_call`, `user_input` or `auth_refresh`.
- `status`: `pending`, `resolved`, `expired` or `cancelled`. **A request is "waiting for you" when it is `pending`.**
- `responseCapability`, with three cases:
  - `live`: the agent waits for the answer during the turn;
  - `message`: the answer starts a new turn;
  - `not_resumable`: it can't be answered.
- `decision`, `feedback`, `answers`: present when the request has been resolved.

Helper functions such as `liveQuestionRequestIds()` show how T3 decides which questions are live: `status: "pending"`, `kind: "user_input"`, `live` capability and the provider's turn running.

## Approval options

Defined in `packages/contracts/src/providerPolicy.ts`:

```ts
ProviderApprovalDecision = "accept" | "acceptForSession" | "acceptAlways" | "decline" | "cancel"

ProviderApprovalOption = {
  decision: ProviderApprovalDecision,
  label: string,            // label already written by the agent: show it as is
  warning?: string,         // for example on "acceptAlways": requires a stronger confirmation
  scope?: "project",
}
```

The options and the text are in the `approval_request` turn item with the same `requestId` as the request:
- `prompt`: the command or the question; `reason`: the reason;
- `options`: absent if the agent doesn't specify any. In that case T3 shows cancel, decline, always allow this session and approve.

In the same way, questions are in the `user_input_request` turn item. The web client does the matching in `packages/client-runtime/src/state/threadRequests.ts` (`derivePendingThreadRequests`).

## Questions with options: `OrchestrationV2UserInputQuestion`

```ts
{
  id, header, question,
  options: [{ label, description, value?, preview? }],
  multiSelect?, minSelections?, allowCustomAnswer?, initialAnswer?, required?
}
```

It has the same shape as Claude Code's multiple-choice questions. The answers are `ProviderUserInputAnswers = Record<string, unknown>`, indexed by question id.

## Answering

It is an orchestration command (`orchestrationV2.ts`), to be sent with `orchestration.dispatchCommand`:

```ts
{
  type: "runtime-request.respond",
  commandId, threadId, requestId,
  decision?: ProviderApprovalDecision,   // for approvals
  feedback?: string,
  answers?: ProviderUserInputAnswers,    // for questions
}
```

Verified on the `v0.1.17` source (`apps/server/src/orchestration-v2/Orchestrator.ts`, `dispatchRuntimeRequestRespond` and `dispatchCommandWithReceipt`):

- **`threadId`** is the thread that contains the request, even if it is a subagent: not the one shown on the knob.
- **`answers`** goes from the question id to the option's `value`, or to its `label` without surrounding spaces if `value` is missing; with `multiSelect`, a list. A key that doesn't match a question causes the answer to be rejected. With Claude Code the id is the text of the question, so it can be long: the bridge sends `q1`, `q2`… to the knob and then maps them back to T3's.
- **A single answer:** T3 rejects a request that is no longer `pending`.
- **Idempotence:** T3 records the outcome of every `commandId`. If it sees one again, it doesn't execute it again and repeats the outcome, including a rejection. The bridge uses a new `commandId` for every confirmation by the user and never resends a command by itself.
- **`Success`** (`{ sequence }`) means that T3 has recorded the answer. Delivery to the agent happens right after: if it fails, T3 writes it in the thread ("Answer delivery not confirmed").
- **`Failure`** has `_tag` `OrchestrationV2DispatchCommandError`, with a text but without a code for the reason. In rare cases it arrives even after the answer has been recorded. The bridge therefore doesn't interpret the text: it reads the request again. `EnvironmentAuthorizationError` instead indicates that the permission is missing: see [A single access](#a-single-access-with-all-the-permissions).
- **`acceptAlways` with `scope: "project"`** also requires `settings:write`: the bridge doesn't ask for it and doesn't offer that option.
- **`responseCapability`:** approvals can be answered only with `live`; questions also with `message`, and in that case the answer starts a new turn.

### Stopping an agent

The bridge sends `run.interrupt`, like the Stop button of T3's clients when they know which run to stop (`dispatchRunInterrupt` in `Orchestrator.ts`, `interruptThreadTurn` in `packages/client-runtime/src/operations/commands.ts`):

```ts
{ type: "run.interrupt", commandId, threadId, runId, holdQueue: true }
```

- **`runId`** is the thread's `activeRunId`, which `subscribeShell` already sends. The command names the run: if another one has begun, T3 doesn't touch it. There is also `thread.stop`, but it stops whatever is in progress: the bridge doesn't use it.
- **`holdQueue: true`** keeps the queued messages on hold, until the user restarts them or writes a new one. Without it, T3 would immediately start the next one. It also stops subagents and background tasks.
- **`Success`** means that T3 has recorded the request: the agent can keep working for a while longer. In the meantime `latestRunStopRequested` is `true`, but it refers to `latestRunId`: if the user writes a message in the meantime, the latest run is the new one, in the queue, and the field goes back to `false` even if `activeRunId` is still stopping. The bridge therefore remembers it until `activeRunId` changes: a second stop would block the new message.
- **Retrying** a stopped run reuses the same `runId`.
- **`Failure`** also arrives if the run has finished in the meantime and, in rare cases, after the stop has been recorded. As with answers, the bridge doesn't interpret the text: it reads again the runs and the `run_interrupt_request` items (`getThreadProjection` with `fields: ["runs", "turnItems"]`).
- **`supportsInterrupt`** is `true` for all the providers of T3 v0.1.17 (Claude, Codex and ACP), so the bridge doesn't check it. If a future provider didn't support it, T3 would reject the command.

There is also `thread.user-input.dismiss` (dismisses a question). Threads have `snoozedUntil`, which is used to "snooze" them.

## How the bridge connects

### Choice: reimplement the minimum

The bridge doesn't reuse T3's code. `packages/contracts` and `packages/client-runtime` are private packages, not published, written for their monorepo: using them would mean including the whole repository (more than 41,000 files) and the `effect` library (78 MB). The bridge needs three RPCs and a few fields: fewer than two thousand lines in `core/Sources/AgentKnobCore/T3/`, comments included.

The price is that a change in T3 doesn't cause compile errors. For this reason the bridge checks the orchestration protocol version (`2`) at every connection and, if it is different, stops with a clear message.

### Pairing and access

1. `GET /.well-known/t3/environment`: server identity, version, protocol and available features. It doesn't require access.
2. The user creates a single-use code, valid for 5 minutes: in T3 from **Settings → Sharing & access → Authorized clients → Create link**, or with `t3 pair` and the two permissions below.
3. `POST /oauth/token` exchanges the code for a token. The bridge asks for the two permissions it needs and no others, even if the code would grant more.
4. `POST /api/auth/websocket-ticket/rpc` gives a 5-minute ticket, which opens `/ws?wsTicket=…&dpop=…&orchestrationProtocol=2`.

The token is bound to a P-256 key (DPoP, RFC 9449). A Bearer token expires after 30 days and forces a new pairing; a DPoP session renews itself, provided the bridge connects at least once every 30 days. Every DPoP proof is an ES256 JWT with method, address, time and an identifier that can be used only once.

Access is revoked in T3 from the same page where the code is created: the bridge appears as `agent-knob`.

#### A single access, with all the permissions

| Permission | Name in T3 | What it is for |
|---|---|---|
| `orchestration:read` | View environment | seeing the agents and their requests |
| `orchestration:operate` | Operate tasks | answering and stopping them |

The bridge has one code, one credential and one WebSocket. **All the permissions are there, or the connection is not valid:** there is no read-only mode, which would show requests that can't be answered without saying why.

- **When the code is used.** T3 grants the intersection between the permissions requested and those of the code, and answers `400` with `reason: "scope_not_granted"` only if it is empty (`EnvironmentAuth.ts`, `exchangeBootstrapCredentialForAccessToken`). A code with only one permission therefore gives a token that is valid but incomplete. The bridge reads `scope` in the response and, if something is missing, saves nothing and says which permission is missing; the previous connection stays as it was. The code, however, is used up, and a useless `agent-knob` client remains in T3, which the user must delete.
- **Saved credentials.** The permissions granted are stored next to the token (`scopes`). If this data is missing, they count as incomplete: the bridge doesn't even connect, and says so even if T3 is off.
- **If T3 denies a permission later** (`EnvironmentAuthorizationError` from an RPC, `insufficient_scope` over HTTP, or a renewal with fewer permissions) the bridge closes the connection, remembers it in the credentials and moves to the same state: T3's agents gone, "needs connecting again" on the knob and in the menu. T3 being off is a different thing: it stays "not responding", and the bridge retries.
- **Revocation.** The permissions of a session are fixed when it is created, and T3 revokes a whole session. On revocation it closes the WebSocket and denies the ticket with `401`: the bridge doesn't retry until the user gives it another code.

### RPC

The format is the JSON of `effect/rpc`, one message per frame:

| Direction | Message |
|---|---|
| bridge → T3 | `{"_tag":"Request","id":"1","tag":"orchestration.subscribeShell","payload":{…},"headers":[]}` |
| T3 → bridge | `{"_tag":"Chunk","requestId":"1","values":[…]}`, to be acknowledged with `{"_tag":"Ack","requestId":"1"}` |
| T3 → bridge | `{"_tag":"Exit","requestId":"1","exit":{"_tag":"Success","value":…}}` or `Failure` with `cause` |
| T3 → bridge | `{"_tag":"Pong"}` every 20 seconds of silence |

**Emoji cut in half.** JavaScript can truncate a text in the middle of an emoji and write only one half, for example `"\ud83d"`. Swift's `JSONDecoder` would reject the whole message: `JSONText.repairingSurrogates` replaces the remaining half with U+FFFD before reading it.

Methods used with the `orchestration:read` permission:

- **`orchestration.subscribeShell`** sends a snapshot (`snapshot`) and then `thread.updated`, `thread.removed`, `project.updated` and `project.removed`. Each thread already has its status, last visit and `pendingRuntimeRequest` (id, type and date of the request). The compact forms and the differences (`compactShell`, `acceptShellDeltas`) are activated only on request, and the bridge doesn't ask for them. If the server says it can (`capabilities`), the bridge sends `omitIdleSubagents` and `omitOlderSettled`, so as not to receive subagents that do nothing and threads finished long ago.
  - A `snapshot` with `resolvedRepositoryIdentityRoots` is **partial**: it updates only some projects and has empty `threads`. It must not be taken for a complete list, otherwise the threads disappear from the knob.
- **`orchestration.getThreadProjection`** with `fields: ["runtimeRequests", "turnItems"]` gives the details of the requests. The bridge calls it only for the threads that are waiting. With `omitCheckpointFiles` and `acceptPrunedOffWindowMessages` the response stays small.

With the `orchestration:operate` permission, `orchestration.dispatchCommand`, and only for two commands: see [Answering](#answering) and [Stopping an agent](#stopping-an-agent).

### Status rules

`core/Sources/AgentKnobCore/T3/Translation.swift` follows the rules of T3's client (`threadStatus.ts`, `threadShell.ts`):

- a thread is "to be looked at" if the last turn finished after the last visit;
- an error already seen is no longer an error, except for a usage limit that has been reached;
- a subagent's request appears on the parent thread; those of the provider's native subagents already arrive from the parent;
- `auth_refresh` and `dynamic_tool_call` are not requests for the user;
- threads that are archived, closed (`settledOverride: "settled"`) or snoozed don't appear, unless they are waiting for you.

Pending guest messages (`pendingGuestMessageCount`) are not handled.
