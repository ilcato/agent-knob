/**
 * The Codex shared service, fake: the same messages, in the same order, as the real one (0.180.0).
 * `terminal` plays the part of whoever is sitting at the terminal.
 */
import { mkdirSync, mkdtempSync, rmSync, symlinkSync } from "node:fs";
import { createServer } from "node:http";
import type { Server } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { WebSocketServer } from "ws";
import type { WebSocket } from "ws";

/** Everything the bridge can ask for, with only the allowed parameters. */
const ALLOWED: Record<string, string[]> = {
  initialize: ["capabilities", "clientInfo"],
  "thread/loaded/list": [],
  "thread/read": ["threadId"],
  "thread/turns/list": ["itemsView", "limit", "sortDirection", "threadId"],
  "thread/resume": ["excludeTurns", "threadId"],
  "thread/unsubscribe": ["threadId"],
  "turn/interrupt": ["threadId", "turnId"],
};
const REFUSALS = ["decline", "cancel"];

export interface CodexAsk {
  method: string;
  params: Record<string, unknown>;
  changes?: unknown[];
}

interface Session {
  id: string;
  turn: string;
  status: "inProgress" | "completed" | "interrupted";
  asks: Map<number, CodexAsk>;
}

/** `cwd`: where it starts; usually it is the session's folder. */
export const command = (text: string, cwd = "/work/shop"): CodexAsk => ({
  method: "item/commandExecution/requestApproval",
  params: {
    kind: "command",
    environmentId: "local",
    command: `/bin/zsh -lc '${text}'`,
    cwd,
    availableDecisions: [
      "accept",
      { acceptWithExecpolicyAmendment: { execpolicy_amendment: text.split(" ").slice(0, 2) } },
      "cancel",
    ],
  },
});

export class FakeCodex {
  readonly folder = mkdtempSync(join(tmpdir(), "ak-"));
  readonly args = ["--codex"];
  readonly env = { CODEX_HOME: join(this.folder, "home") };
  /** The bridge's answers that closed a request, and the accepted stops. */
  readonly commands: { id?: number; result?: unknown; stop?: string }[] = [];
  /** What the bridge should not have sent. */
  readonly problems: string[] = [];
  /** Before the bridge's next answer the terminal answers, with this decision. */
  terminalFirst?: string;
  readonly #sessions = new Map<string, Session>();
  readonly #followed = new Set<string>();
  #server?: Server;
  #socket?: WebSocket;
  #nextId = 0;

  async start(): Promise<void> {
    // Like the real one: the known path is a link to a shorter one.
    const path = join(this.folder, "s");
    rmSync(path, { force: true });
    mkdirSync(join(this.env.CODEX_HOME, "app-server-control"), { recursive: true });
    const link = join(this.env.CODEX_HOME, "app-server-control/app-server-control.sock");
    rmSync(link, { force: true });
    symlinkSync(path, link);
    this.#server = createServer();
    new WebSocketServer({ server: this.#server }).on("connection", (socket) => {
      this.#socket = socket;
      this.#followed.clear();
      socket.on("message", (data) => this.#receive(JSON.parse(String(data))));
    });
    await new Promise<void>((resolve) => this.#server?.listen(path, resolve));
  }

  stop(): void {
    this.#socket?.terminate();
    this.#server?.close();
    rmSync(join(this.folder, "s"), { force: true });
    this.#sessions.clear();
  }

  clean(): void {
    this.stop();
    rmSync(this.folder, { recursive: true, force: true });
  }

  /** The sessions the bridge keeps loaded. */
  get followed(): string[] {
    return [...this.#followed];
  }

  get pending(): { id: number; threadId: string }[] {
    return [...this.#sessions.values()].flatMap(({ id, asks }) => [...asks.keys()].map((ask) => ({ id: ask, threadId: id })));
  }

  work(id: string, turn = "turn-1", { announce = true } = {}): void {
    const session = this.#sessions.get(id) ?? { id, turn, status: "inProgress", asks: new Map() };
    const isNew = !this.#sessions.has(id);
    this.#sessions.set(id, Object.assign(session, { turn, status: "inProgress" }));
    if (!announce) return;
    if (isNew) this.#push("thread/started", { thread: this.#thread(session) });
    this.#pushStatus(session);
  }

  /** An agent asks something: returns the number of the request. */
  ask(threadId: string, ask: CodexAsk): number {
    this.work(threadId);
    const id = this.#nextId++;
    const session = this.#session(threadId);
    session.asks.set(id, ask);
    this.#pushStatus(session);
    if (this.#followed.has(threadId)) this.#sendAsk(session, id, ask);
    return id;
  }

  /** Whoever is at the terminal answers. */
  terminal(id: number, decision: string): void {
    const session = [...this.#sessions.values()].find(({ asks }) => asks.has(id));
    if (session) this.#settle(session, id, REFUSALS.includes(decision));
  }

  #session(id: string): Session {
    const session = this.#sessions.get(id);
    if (!session) throw new Error(`there is no session ${id}`);
    return session;
  }

  #thread({ id, status, asks }: Session) {
    const flags = [...asks.values()].map(({ method }) => (method.endsWith("requestUserInput") ? "waitingOnUserInput" : "waitingOnApproval"));
    return {
      id,
      preview: `Task ${id}`,
      name: null,
      cwd: "/work/shop",
      parentThreadId: null,
      updatedAt: 1_798_207_266,
      status: status === "inProgress" ? { type: "active", activeFlags: flags } : { type: "idle" },
    };
  }

  #push(method: string, params: unknown): void {
    this.#socket?.send(JSON.stringify({ method, params }));
  }

  #pushStatus(session: Session): void {
    this.#push("thread/status/changed", { threadId: session.id, status: this.#thread(session).status });
  }

  #sendAsk({ id: threadId, turn: turnId }: Session, id: number, { method, params, changes }: CodexAsk): void {
    const itemId = `step-${id}`;
    if (changes) this.#push("item/started", { threadId, turnId, item: { type: "fileChange", id: itemId, status: "inProgress", changes } });
    this.#socket?.send(
      JSON.stringify({ method, id, params: { threadId, turnId, itemId, startedAtMs: 1_798_207_300_000 + id, ...params } }),
    );
  }

  #settle(session: Session, id: number, isRefusal: boolean): void {
    const ask = session.asks.get(id);
    session.asks.delete(id);
    const threadId = session.id;
    const isFollowed = this.#followed.has(threadId);
    if (isFollowed) this.#push("serverRequest/resolved", { threadId, requestId: id });
    this.#pushStatus(session);
    if (!isFollowed || ask?.method.endsWith("requestUserInput")) return;
    const item = { type: "commandExecution", id: `step-${id}`, status: isRefusal ? "declined" : "completed" };
    this.#push("item/completed", { threadId, turnId: session.turn, item });
  }

  #receive(message: { id?: number; method?: string; params?: Record<string, string>; result?: { decision?: unknown } }): void {
    const { id, method, params = {}, result } = message;
    if (method === undefined) return this.#receiveAnswer(id, result);
    if (method === "initialized" && id === undefined) return;
    if (id === undefined || String(ALLOWED[method]) !== String(Object.keys(params).toSorted())) {
      this.problems.push(JSON.stringify(message));
      return;
    }
    const reply = (value: unknown) => this.#socket?.send(JSON.stringify({ id, result: value }));
    const refuse = (text: string) => this.#socket?.send(JSON.stringify({ id, error: { code: -32600, message: text } }));
    if (method === "initialize") return void reply({ userAgent: "codex-tui/0.180.0 (Mac OS)" });
    if (method === "thread/loaded/list") return void reply({ data: [...this.#sessions.keys()], nextCursor: null });
    const session = this.#sessions.get(params.threadId ?? "");
    if (!session) return void refuse(`no rollout found for thread id ${params.threadId}`);
    switch (method) {
      case "thread/read":
        return void reply({ thread: this.#thread(session), readState: { firstUnread: null, revision: "r" } });
      case "thread/turns/list":
        return void reply({ data: [{ id: session.turn, status: session.status, startedAt: 1_798_207_266, items: [] }] });
      case "thread/unsubscribe":
        this.#followed.delete(session.id);
        return void reply({ status: "unsubscribed" });
      case "thread/resume":
        this.#followed.add(session.id);
        reply({ thread: this.#thread(session) });
        for (const [ask, value] of session.asks) this.#sendAsk(session, ask, value);
        return;
      case "turn/interrupt":
        if (session.status !== "inProgress") return void refuse("no active turn to interrupt");
        if (session.turn !== params.turnId) return void refuse(`expected active turn id ${params.turnId}`);
        this.commands.push({ stop: session.turn });
        reply({});
        session.status = "interrupted";
        session.asks.clear();
        return void this.#pushStatus(session);
    }
  }

  #receiveAnswer(id: number | undefined, result: { decision?: unknown } | undefined): void {
    if (id !== undefined && this.terminalFirst) this.terminal(id, this.terminalFirst);
    const session = [...this.#sessions.values()].find(({ asks }) => asks.has(id ?? -1));
    // An answer to a request that is no longer there does nothing.
    if (!session || id === undefined) return;
    this.commands.push({ id, result });
    this.#settle(session, id, REFUSALS.includes(String(result?.decision)));
  }
}
