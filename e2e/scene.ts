/**
 * From the finger to the programs: the knob's real interface and the real Swift bridge, with fake T3, Codex and Claude Code.
 * Every case has its own. The rule that applies to all of them: at most one command arrives for every confirmation, and it
 * is the one confirmed.
 */
import assert from "node:assert/strict";
import { test } from "node:test";
import type { WaitingItem } from "./protocol.ts";
import { PERMISSIONS, startBridge } from "./bridge.ts";
import type { Bridge } from "./bridge.ts";
import { FakeClaude } from "./fake-claude.ts";
import { FakeCodex } from "./fake-codex.ts";
import { FakeT3 } from "./fake-t3.ts";
import type { Ask } from "./fake-t3.ts";
import { Knob } from "./knob.ts";

export interface Scene {
  t3: FakeT3;
  /** Connected only with `withCodex`. */
  codex: FakeCodex;
  /** Connected only with `withClaude`. */
  claude: FakeClaude;
  bridge: Bridge;
  knob: Knob;
  note(text: string): void;
}

export function scenario(
  name: string,
  body: (scene: Scene) => Promise<void>,
  { scopes = PERMISSIONS as string[] | null, withCodex = false, withClaude = false } = {},
): void {
  test(name, { timeout: 60_000 }, async (context) => {
    const t3 = new FakeT3();
    await t3.start();
    const codex = new FakeCodex();
    if (withCodex) await codex.start();
    const claude = new FakeClaude();
    const bridge = await startBridge(t3, scopes, [...(withCodex ? [codex] : []), ...(withClaude ? [claude] : [])]);
    const knob = new Knob(bridge.url, bridge.key);
    context.after(async () => {
      knob.close();
      bridge.stop();
      codex.clean();
      claude.clean();
      await t3.stop();
    });
    try {
      await knob.connect();
      // If a permission is missing the bridge doesn't even connect.
      const isComplete = PERMISSIONS.every((name) => scopes?.includes(name));
      const source = isComplete ? "online" : "unpaired";
      await knob.until(`T3 is ${source}`, () => lastState(knob)?.source === source);
      // A knob that has been still for a while opens the next request by itself.
      await knob.run(30_000);
      for (const name of [...(withCodex ? ["Codex"] : []), ...(withClaude ? ["Claude Code"] : [])]) {
        await knob.until(`${name} connected`, () => bridge.log.some((line) => line.startsWith(`Connected to ${name}`)));
      }
      await body({ t3, codex, claude, bridge, knob, note: (text) => context.diagnostic(text) });
      // If anything has been left in the queue, it comes out here.
      await knob.pass(500);
      assert.deepEqual([...t3.problems, ...codex.problems, ...claude.problems], []);
      const count = t3.commands.length + codex.commands.length + claude.commands.length;
      assert.ok(count <= knob.responses.length, "more commands than confirmations");
      assert.equal(new Set(knob.responses.map(({ responseId }) => responseId)).size, knob.responses.length);
    } catch (error) {
      context.diagnostic(`bridge log:\n${bridge.log.slice(1).join("\n")}`);
      throw error;
    }
  });
}

export function lastState(knob: Knob) {
  return knob.received.findLast((message) => message.type === "state");
}

export function waitingItem(knob: Knob, id: string): WaitingItem {
  const item = lastState(knob)?.waiting.find(({ requestId }) => requestId === id);
  assert.ok(item, `${id} is not in the state`);
  return item;
}

/** The agent asks, and the request has been on the screen long enough to be able to choose. */
export async function show({ t3, knob }: Scene, ask: Ask): Promise<void> {
  t3.ask(ask);
  await knob.until(`${ask.id} opens`, ({ view, request }) => view === "request" && request === ask.id);
  await knob.run(1000);
}

/** The outcome of the last answer sent. */
export async function outcome(knob: Knob): Promise<string> {
  const { responseId } = knob.responses.at(-1) ?? {};
  const find = () => knob.results.find((result) => result.responseId === responseId);
  await knob.until("the outcome", () => find() !== undefined);
  return find()?.ok ? "ok" : (find()?.code ?? "no code");
}

/** Brings to the screen a request that is already there, from any screen. */
export async function open(knob: Knob, id: string): Promise<void> {
  await knob.until(`${id} arrives`, () => lastState(knob)?.waiting.some(({ requestId }) => requestId === id) === true);
  for (let i = 0; i < 6 && knob.screen.request !== id; ++i) {
    if (knob.screen.view !== "request" && knob.screen.view !== "dial") await knob.button();
    await knob.swipe("left");
    await knob.run(1000);
  }
  assert.equal(knob.screen.request, id);
  await knob.run(1000);
}
