/**
 * The knob without the board: the firmware's real interface (firmware/sim/sim_link.c) connected to
 * the bridge the way bridge_client.c does it, with the same encryption.
 */
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { setTimeout as sleep } from "node:timers/promises";
import { WebSocket } from "ws";
import { clientTls } from "./knob-tls.ts";
import { PROTOCOL_VERSION } from "./protocol.ts";
import type { BridgeMessage, ResultMessage } from "./protocol.ts";

/** What is on the screen: see report() in sim_link.c. */
export interface Screen {
  view: "dial" | "request" | "detail" | "sent" | "resolved" | "thread" | "settings" | "adjust" | "info";
  request?: string;
  text?: string;
  canAnswer?: boolean;
  /** 0 at rest, then the options from 1. */
  focus?: number;
  items?: number;
  question?: number;
  /** The option in focus, or confirm, send, restart. */
  item?: string;
  lock?: "open" | "unread" | "computer";
  hold?: boolean;
  /** The open thread, and whether it has the button to stop it. */
  thread?: string;
  canStop?: boolean;
  toast?: string;
  /** Waiting for the outcome of an answer or of a stop. */
  sending: boolean;
  /** Answers sent since startup. */
  sent: number;
  response?: Record<string, unknown>;
}

/** The firmware splits messages into fragments of this size. */
const FRAGMENT = 4096;
const CENTER = "233 233";
/** The low button, on the screen of a thread. */
const LOW_BUTTON = "233 373";

export class Knob {
  screen: Screen = { view: "dial", sending: false, sent: 0 };
  /** Everything that arrived from the bridge, in order, after the screen showed it. */
  readonly received: BridgeMessage[] = [];
  /** The answers the interface sent. */
  readonly responses: Record<string, unknown>[] = [];
  /** For each one, the text that was on the screen before the gesture that sent it. */
  readonly confirmed: (string | undefined)[] = [];

  readonly #process;
  readonly #lines;
  #queue: Promise<unknown> = Promise.resolve();
  #socket?: WebSocket;
  readonly #url: string;
  readonly #key: string;

  constructor(url: string, key: string) {
    const program = process.env.KNOB_SIM;
    assert.ok(program, "KNOB_SIM is missing: use npm test");
    this.#url = url;
    this.#key = key;
    this.#process = spawn(program, ["--link"], { stdio: ["pipe", "pipe", "inherit"] });
    this.#lines = createInterface(this.#process.stdout)[Symbol.asyncIterator]();
  }

  async connect(): Promise<void> {
    const socket = new WebSocket(this.#url, clientTls(this.#key));
    this.#socket = socket;
    socket.on("message", (data) => {
      const message = JSON.parse(String(data)) as BridgeMessage;
      void this.#order(`message ${JSON.stringify(message)}`).then(() => this.received.push(message));
      if (message.type === "hello") void this.#order("link 1");
    });
    await new Promise<void>((resolve, reject) => socket.once("open", resolve).once("error", reject));
    this.#transmit({ type: "hello", protocol: PROTOCOL_VERSION, device: "e2e", firmware: "0" });
  }

  /** The Wi-Fi drops. */
  async disconnect(): Promise<void> {
    this.#socket?.removeAllListeners("message").terminate();
    this.#socket = undefined;
    await this.#order("link 0");
  }

  close(): void {
    this.#socket?.terminate();
    this.#process.stdin.end();
  }

  #transmit(message: unknown): void {
    const data = Buffer.from(typeof message === "string" ? message : JSON.stringify(message));
    for (let start = 0; start < data.length; start += FRAGMENT) {
      const end = start + FRAGMENT;
      this.#socket?.send(data.subarray(start, end), { binary: false, fin: end >= data.length });
    }
  }

  /** A message written by hand, as from a faulty or malicious knob. */
  forge(message: Record<string, unknown>): void {
    this.#transmit(message);
  }

  /** A command to the interface. One at a time, in the order they were given. */
  #order(line: string): Promise<Screen> {
    const reply = this.#queue.then(async () => {
      this.#process.stdin.write(`${line}\n`);
      const value: string = (await this.#lines.next()).value ?? "(it closed)";
      assert.ok(value.startsWith("{"), `the interface reports: ${value}`);
      const screen = JSON.parse(value) as Screen;
      const { sent, text } = this.screen;
      this.screen = screen;
      if (screen.response) {
        assert.equal(screen.sent - sent, 1, "a single gesture sent several answers");
        assert.match(line, /^(down|stay|up)/, "an answer was sent without a gesture");
        this.responses.push(screen.response);
        this.confirmed.push(text);
        this.#transmit(screen.response);
      }
      return screen;
    });
    this.#queue = reply.catch(() => {});
    return reply;
  }

  // Time passes for the interface only when it is asked to.

  run(ms: number): Promise<Screen> {
    return this.#order(`run ${ms}`);
  }

  /** Lets the same time pass for the interface, for the bridge and for T3. */
  async pass(ms: number): Promise<Screen> {
    const end = Date.now() + ms;
    while (Date.now() < end) {
      await sleep(20);
      await this.run(20);
    }
    return this.screen;
  }

  async until(what: string, condition: (screen: Screen) => boolean, limit = 10_000): Promise<Screen> {
    const deadline = Date.now() + limit;
    while (!condition(this.screen)) {
      assert.ok(Date.now() < deadline, `timed out: ${what}. On the screen: ${JSON.stringify(this.screen)}`);
      await this.pass(20);
    }
    return this.screen;
  }

  // Gestures

  async tap(): Promise<Screen> {
    await this.down(100);
    return this.up();
  }

  /** Keeps pressing and then lifts the finger. */
  async hold(ms: number): Promise<Screen> {
    await this.down(ms);
    return this.up();
  }

  /** In the center, or on the low button of a thread. */
  down(ms: number): Promise<Screen> {
    return this.#order(`down ${this.#target} ${ms}`);
  }

  stay(ms: number): Promise<Screen> {
    return this.#order(`stay ${this.#target} ${ms}`);
  }

  get #target(): string {
    return this.screen.view === "thread" ? LOW_BUTTON : CENTER;
  }

  up(): Promise<Screen> {
    return this.#order("up");
  }

  async turn(detents = 1): Promise<Screen> {
    for (let i = 0; i < Math.abs(detents); ++i) await this.#order(`knob ${Math.sign(detents)}`);
    return this.screen;
  }

  /** Turns the knob until the option is in focus. */
  async choose(item: string): Promise<Screen> {
    for (let i = 0; i <= (this.screen.items ?? 0) + 1; ++i) {
      if (this.screen.item === item) return this.run(300);
      await this.turn();
    }
    assert.fail(`"${item}" is not there. On the screen: ${JSON.stringify(this.screen)}`);
  }

  /** The side button. */
  button(): Promise<Screen> {
    return this.#order("button");
  }

  swipe(direction: "left" | "right" | "up" | "down"): Promise<Screen> {
    const points = { left: "330 233 200 233", right: "150 233 300 233", up: "233 300 233 150", down: "233 150 233 300" };
    return this.#order(`drag ${points[direction]}`);
  }

  /** Opens the Detail, reads it to the end and goes back to the request. */
  async readAll(): Promise<Screen> {
    await this.swipe("up");
    assert.equal(this.screen.view, "detail");
    await this.turn(40);
    await this.run(500); // right after a detent the tap doesn't count
    await this.swipe("right");
    return this.run(800);
  }

  get results(): ResultMessage[] {
    return this.received.filter((message) => message.type === "result");
  }
}
