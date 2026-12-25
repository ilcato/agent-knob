/**
 * A fake T3 Code that can be answered, with the same protocol as v0.1.17. The bridge connects only
 * once, with the permissions to read and to answer. It records every command received and rejects
 * those that T3 would reject.
 */
import { randomBytes, randomUUID } from "node:crypto";
import { createServer } from "node:http";
import type { AddressInfo, Socket } from "node:net";
import { WebSocketServer } from "ws";
import type { WebSocket } from "ws";

export const ENVIRONMENT = "env";
const CREATED_AT = "2026-12-24T17:42:00Z";

interface Option {
  decision: string;
  label?: string;
  warning?: string;
}

interface Question {
  id: string;
  header: string;
  question: string;
  options: { label: string; value?: string; description?: string }[];
  multiSelect?: boolean;
  minSelections?: number;
}

/** A request from an agent. */
export interface Ask {
  id: string;
  kind: string;
  prompt?: string;
  options?: Option[];
  questions?: Question[];
  /** A subagent makes it: the knob shows the parent thread. */
  fromSubagent?: boolean;
}

export interface Command {
  type: string;
  commandId: string;
  threadId: string;
  requestId?: string;
  decision?: string;
  answers?: Record<string, string | string[]>;
  /** With `run.interrupt`: the run to stop. */
  runId?: string;
  holdQueue?: boolean;
}

/** An agent's run; `run` is null when it has finished. */
interface Work {
  run: string | null;
  isStopping: boolean;
}

/** What T3 does when it gets a valid answer, or a stop. */
export type Behavior =
  | "accept"
  /** Whoever follows the list knows about the answer before the one who sent it. */
  | "accept-update-first"
  /** It executes it, but the connection drops before the outcome. */
  | "accept-then-drop"
  /** The connection drops and the answer is lost. */
  | "drop"
  | "refuse"
  /** It no longer allows the bridge to answer. */
  | "unauthorized"
  /** Someone else answered an instant earlier, or the run finished by itself. */
  | "resolved-elsewhere";

export class FakeT3 {
  behavior: Behavior = "accept";
  /** Every command that arrived, even if rejected. */
  readonly commands: Command[] = [];
  /** For each one, the text the request had at that moment. */
  readonly prompts: (string | undefined)[] = [];
  /** What a correct bridge would never do. */
  readonly problems: string[] = [];
  readonly token = randomUUID();
  /** How long it takes to give the details of a request. */
  detailsDelay = 0;

  /** By thread, like the requests: `t-` and the same id. */
  #works = new Map<string, Work>();
  #asks = new Map<string, { ask: Ask; pending: boolean }>();
  #tickets = new Set<string>();
  #sockets = new Set<WebSocket>();
  #subscriptions = new Map<WebSocket, string>();
  #revoked = false;
  #port = 0;
  #connections = new Set<Socket>();
  #http = createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += chunk));
    request.on("end", () => {
      const reply = (status: number, value: unknown) => {
        response.writeHead(status, { "content-type": "application/json" });
        response.end(JSON.stringify(value));
      };
      if (request.url === "/.well-known/t3/environment") {
        reply(200, {
          environmentId: ENVIRONMENT,
          label: "fake",
          serverVersion: "0.1.17",
          orchestrationProtocolVersion: 2,
          capabilities: { shellOlderSettled: true },
        });
        return;
      }
      const isKnown = request.headers.authorization === `DPoP ${this.token}`;
      const isValid = isKnown && request.headers.dpop && !this.#revoked;
      if (request.url !== "/api/auth/websocket-ticket/rpc") {
        this.problems.push(`unexpected request: ${request.method} ${request.url}`);
        reply(404, {});
      } else if (isValid) {
        const ticket = randomBytes(12).toString("base64");
        this.#tickets.add(ticket);
        reply(200, { ticket, expiresAt: CREATED_AT });
      } else {
        reply(401, { code: "auth_invalid", reason: "invalid_credential" });
      }
    });
  });

  get url(): string {
    return `http://127.0.0.1:${this.#port}`;
  }

  /** The requests without an answer. */
  get pending(): string[] {
    return [...this.#asks].filter(([, { pending }]) => pending).map(([id]) => id);
  }

  /** The bridge is connected. */
  get isOpen(): boolean {
    return this.#sockets.size > 0;
  }

  constructor() {
    this.#http.on("connection", (socket) => {
      this.#connections.add(socket);
      socket.on("close", () => this.#connections.delete(socket));
    });
    new WebSocketServer({ server: this.#http, path: "/ws" }).on("connection", (socket, request) => {
      const query = new URL(request.url ?? "", "http://x").searchParams;
      const ticket = query.get("wsTicket") ?? "";
      if (!this.#tickets.delete(ticket) || !query.get("dpop") || query.get("orchestrationProtocol") !== "2") {
        this.problems.push("connection without a valid ticket");
        socket.terminate();
        return;
      }
      this.#sockets.add(socket);
      socket.on("close", () => {
        this.#sockets.delete(socket);
        this.#subscriptions.delete(socket);
      });
      socket.on("message", (data) => this.#receive(socket, JSON.parse(String(data))));
    });
  }

  /** Turns on, on the same port as before if it had already been on. */
  async start(): Promise<void> {
    await new Promise<void>((resolve) => this.#http.listen(this.#port, "127.0.0.1", resolve));
    this.#port = (this.#http.address() as AddressInfo).port;
  }

  /** Turns off abruptly, without saying goodbye. */
  async stop(): Promise<void> {
    if (!this.#http.listening) return;
    const closed = new Promise<void>((resolve) => this.#http.close(() => resolve()));
    for (const socket of this.#connections) socket.destroy();
    await closed;
  }

  /** An agent asks something, or changes what it is asking. */
  ask(ask: Ask, { announce = true } = {}): void {
    this.#asks.set(ask.id, { ask, pending: true });
    if (announce) this.#announce(ask.id);
  }

  /** An agent begins a run, or finishes if `run` is null. */
  work(id: string, run: string | null, { announce = true } = {}): void {
    this.#works.set(id, { run, isStopping: false });
    if (announce) this.#announce(id);
  }

  /** Someone presses Stop on the computer. */
  stopFromComputer(id: string, { announce = true } = {}): void {
    const work = this.#works.get(id);
    if (!work) throw new Error(`unknown run: ${id}`);
    work.isStopping = true;
    if (announce) this.#announce(id);
  }

  /** Someone answered on the computer. Without `announce`, whoever follows the list doesn't know yet. */
  resolve(id: string, { announce = true } = {}): void {
    const entry = this.#asks.get(id);
    if (!entry) throw new Error(`unknown request: ${id}`);
    entry.pending = false;
    if (announce) this.#announce(id);
  }

  /** The user deletes the bridge from the authorized clients. */
  revoke(): void {
    this.#revoked = true;
    for (const socket of this.#sockets) socket.terminate();
  }

  #threads(id: string): Record<string, unknown>[] {
    const { ask, pending = false } = this.#asks.get(id) ?? {};
    const request = ask && pending ? { id, kind: ask.kind, createdAt: CREATED_AT } : null;
    const work = this.#works.get(id);
    const runs = work && {
      activeRunId: work.run,
      latestRunId: work.run ?? "finished",
      latestRunStopRequested: work.isStopping,
    };
    const thread = {
      id: `t-${id}`,
      projectId: "p1",
      title: `Task ${id}`,
      providerInstanceId: "claudeAgent",
      status: work?.run === null ? "interrupted" : "running",
      ...runs,
      pendingRuntimeRequest: ask?.fromSubagent ? null : request,
      lineage: { parentThreadId: null, relationshipToParent: null },
      settledOverride: null,
      updatedAt: CREATED_AT,
      archivedAt: null,
      deletedAt: null,
    };
    if (!ask?.fromSubagent) return [thread];
    const lineage = { parentThreadId: thread.id, relationshipToParent: "subagent" };
    return [thread, { ...thread, id: this.#owner(ask), pendingRuntimeRequest: request, lineage }];
  }

  /** The thread that contains the request. */
  #owner(ask: Ask): string {
    return ask.fromSubagent ? `t-${ask.id}-sub` : `t-${ask.id}`;
  }

  #announce(id: string): void {
    const values = this.#threads(id).map((thread) => ({ kind: "thread.updated", location: "active", thread }));
    for (const [socket, requestId] of this.#subscriptions) this.#send(socket, { _tag: "Chunk", requestId, values });
  }

  #send(socket: WebSocket, message: unknown): void {
    socket.send(JSON.stringify(message));
  }

  #receive(socket: WebSocket, message: any): void {
    const requestId = message.id;
    const succeed = (value: unknown) =>
      this.#send(socket, { _tag: "Exit", requestId, exit: { _tag: "Success", value } });
    const fail = (tag: string) =>
      this.#send(socket, {
        _tag: "Exit",
        requestId,
        exit: { _tag: "Failure", cause: [{ _tag: "Fail", error: { _tag: tag, message: "rejected" } }] },
      });
    if (message._tag !== "Request") return;
    switch (message.tag) {
      case "orchestration.subscribeShell": {
        this.#subscriptions.set(socket, requestId);
        const ids = new Set([...this.#asks.keys(), ...this.#works.keys()]);
        const threads = [...ids].flatMap((id) => this.#threads(id));
        const snapshot = { projects: [{ id: "p1", title: "shop" }], threads };
        this.#send(socket, { _tag: "Chunk", requestId, values: [{ kind: "snapshot", snapshot }] });
        break;
      }
      case "orchestration.getThreadProjection": {
        // The content is that of when the question arrives, not of when the answer is sent.
        const value = this.#projection(message.payload);
        setTimeout(() => succeed(value), this.detailsDelay);
        break;
      }
      case "orchestration.dispatchCommand":
        this.#dispatch(socket, message.payload, () => succeed({ sequence: 7 }), () =>
          fail(
            this.behavior === "unauthorized" ? "EnvironmentAuthorizationError" : "OrchestrationV2DispatchCommandError",
          ),
        );
        break;
      default:
        this.problems.push(`unexpected call: ${message.tag}`);
    }
  }

  /** Only the parts asked for, like T3. */
  #projection({ threadId, fields }: { threadId: string; fields: string[] }): Record<string, unknown> {
    const { ask, pending } = [...this.#asks.values()].find(({ ask }) => this.#owner(ask) === threadId) ?? {};
    const work = this.#works.get(threadId.replace(/^t-/, ""));
    const items: unknown[] = [{ type: "assistant_message", prompt: 7 }];
    const requests: unknown[] = [];
    if (ask) {
      const { id, kind, prompt, options, questions } = ask;
      const status = pending ? "pending" : "resolved";
      requests.push({ id, kind, status, createdAt: CREATED_AT, responseCapability: { type: "live" } });
      items.push(
        kind === "user_input"
          ? { type: "user_input_request", requestId: id, questions }
          : { type: "approval_request", requestId: id, prompt, options },
      );
    }
    if (work?.isStopping) items.push({ type: "run_interrupt_request", runId: work.run, status: "completed" });
    const runs = [
      { id: "old", ordinal: 1, status: "completed" },
      ...(work?.run ? [{ id: work.run, ordinal: 2, status: "running" }] : []),
    ];
    const all = { runtimeRequests: requests, turnItems: items, runs };
    return Object.fromEntries(Object.entries(all).filter(([name]) => fields.includes(name)));
  }

  #dispatch(socket: WebSocket, command: Command, succeed: () => void, fail: () => void): void {
    if (this.commands.some(({ commandId }) => commandId === command.commandId)) {
      this.problems.push("the same command arrived twice");
    }
    this.commands.push(command);
    const isStop = command.type === "run.interrupt";
    const id = isStop ? command.threadId.replace(/^t-/, "") : (command.requestId ?? "");
    const entry = this.#asks.get(id);
    const work = this.#works.get(id);
    this.prompts.push(isStop ? undefined : entry?.ask.prompt);
    const problem = isStop ? this.#stopProblem(command, work) : this.#problem(command, entry?.ask);
    if (problem) {
      this.problems.push(`invalid command, ${problem}: ${JSON.stringify(command)}`);
      fail();
      return;
    }
    const isPossible = isStop ? work?.run === command.runId && !work?.isStopping : entry?.pending;
    if (!isPossible) {
      fail();
      return;
    }
    const execute = () => {
      if (isStop && work) work.isStopping = true;
      else if (entry) entry.pending = false;
    };
    switch (this.behavior) {
      case "accept":
        execute();
        succeed();
        this.#announce(id);
        break;
      case "accept-update-first":
        execute();
        this.#announce(id);
        // Longer than the bridge waits before publishing a change.
        setTimeout(succeed, 400);
        break;
      case "accept-then-drop":
        execute();
        socket.terminate();
        this.#announce(id);
        break;
      case "drop":
        socket.terminate();
        break;
      case "refuse":
      case "unauthorized":
        fail();
        break;
      case "resolved-elsewhere":
        if (isStop && work) work.run = null;
        else execute();
        fail();
        break;
    }
  }

  #stopProblem(command: Command, work: Work | undefined): string | undefined {
    if (!command.commandId) return "commandId is missing";
    if (!work) return "unknown thread";
    if (!command.runId) return "runId is missing";
    // Without it, T3 would immediately start the queued message.
    return command.holdQueue === true ? undefined : "holdQueue is missing";
  }

  /** The same checks as T3, stricter where T3 trusts the client. */
  #problem(command: Command, ask: Ask | undefined): string | undefined {
    if (command.type !== "runtime-request.respond") return "unknown type";
    if (!command.commandId) return "commandId is missing";
    if (!ask) return "unknown request";
    if (command.threadId !== this.#owner(ask)) return "wrong thread";
    if (ask.kind !== "user_input") {
      if (command.answers) return "answers to an approval";
      return ask.options?.some(({ decision }) => decision === command.decision) ? undefined : "decision not offered";
    }
    const { answers = {} } = command;
    const questions = ask.questions ?? [];
    if (command.decision) return "decision for a question";
    if (Object.keys(answers).length !== questions.length) return "different number of answers";
    for (const { id, options, multiSelect, minSelections = 1 } of questions) {
      const answer = answers[id];
      const values = options.map(({ label, value }) => value ?? label);
      if (Array.isArray(answer) !== (multiSelect === true)) return `shape of the answer to ${id}`;
      const chosen = [answer ?? []].flat();
      if (chosen.length < (multiSelect ? minSelections : 1)) return `too few answers to ${id}`;
      if (!chosen.every((value) => values.includes(value))) return `answer not offered for ${id}`;
    }
    return undefined;
  }
}
