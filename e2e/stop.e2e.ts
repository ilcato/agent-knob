/** Stopping a working agent, from the finger to T3. */
import assert from "node:assert/strict";
import { describe } from "node:test";
import type { FakeT3 } from "./fake-t3.ts";
import type { Knob } from "./knob.ts";
import { lastState, outcome, scenario } from "./scene.ts";
import type { Scene } from "./scene.ts";

const stopId = (knob: Knob) => lastState(knob)?.threads.find(({ id }) => id === "t-a")?.stopId;

/** The agent is working and its thread is open on the knob. */
async function open({ t3, knob }: Scene, run = "run-1"): Promise<void> {
  t3.work("a", run);
  await knob.until("the agent working", () => lastState(knob)?.threads.length === 1);
  await knob.turn();
  await knob.run(400);
  await knob.tap();
  assert.equal(knob.screen.thread, "t-a");
  await knob.run(1000);
}

function stops(t3: FakeT3) {
  return t3.commands.map(({ type, threadId, runId }) => [type, threadId, runId]);
}

describe("stopping an agent from the knob", { concurrency: 6 }, () => {
  scenario("a long press stops it, only once", async (scene) => {
    const { t3, knob } = scene;
    await open(scene);
    assert.equal(knob.screen.canStop, true);
    for (const ms of [100, 600, 1100]) await knob.hold(ms);
    await knob.pass(300);
    assert.equal(knob.responses.length, 0, "it requires the full press");

    await knob.run(1000);
    await knob.down(1300);
    await knob.stay(2000);
    await knob.up();
    assert.equal(await outcome(knob), "ok");
    assert.equal(knob.screen.view, "sent");
    assert.deepEqual(knob.results[0], { type: "result", responseId: knob.responses[0]?.responseId, ok: true });
    assert.deepEqual(stops(t3), [["run.interrupt", "t-a", "run-1"]]);

    // The agent is stopping: it is still working, but the button is no longer there.
    await knob.until("the state without stopId", () => stopId(knob) === undefined);
    assert.equal(lastState(knob)?.threads[0]?.status, "running");
    await knob.until("back to the thread or to the Dial", ({ view }) => view !== "sent");
    assert.notEqual(knob.screen.canStop, true);
    await knob.run(1000);
    await knob.hold(1500);
    assert.equal(knob.responses.length, 1);
  });

  scenario("a run that began under the finger isn't stopped", async (scene) => {
    const { t3, knob } = scene;
    await open(scene);
    const before = stopId(knob);
    await knob.down(600);
    t3.work("a", "run-2");
    await knob.until("the new run", () => stopId(knob) !== before);
    await knob.stay(2000);
    await knob.up();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);

    // The new one is stopped with a new gesture.
    await knob.run(1000);
    await knob.hold(1300);
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(stops(t3), [["run.interrupt", "t-a", "run-2"]]);
  });

  scenario("a run that began an instant earlier isn't stopped", async (scene) => {
    const { t3, knob } = scene;
    await open(scene);
    t3.work("a", "run-2", { announce: false });
    await knob.hold(1300);
    assert.equal(await outcome(knob), "changed");
    assert.equal(knob.screen.toast, "It moved on: check it");
    assert.deepEqual(t3.commands, []);
  });

  scenario("an agent that has just finished", async (scene) => {
    const { t3, knob } = scene;
    await open(scene);
    t3.work("a", null, { announce: false });
    await knob.hold(1300);
    assert.equal(await outcome(knob), "resolved");
    assert.equal(knob.screen.toast, "Nothing to stop");
    assert.deepEqual(t3.commands, []);
  });

  scenario("an agent that finishes while the stop is in transit", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "resolved-elsewhere";
    await open(scene);
    await knob.hold(1300);
    assert.equal(await outcome(knob), "resolved");
    assert.equal(knob.screen.toast, "Nothing to stop");
    assert.equal(t3.commands.length, 1);
  });

  scenario("stopped on the computer an instant earlier", async (scene) => {
    const { t3, knob } = scene;
    await open(scene);
    t3.stopFromComputer("a", { announce: false });
    await knob.hold(1300);
    // T3 rejects the second stop, but the agent really is stopping.
    assert.equal(await outcome(knob), "ok");
    assert.equal(t3.commands.length, 1);
    await knob.until("the state without stopId", () => stopId(knob) === undefined);
  });

  scenario("stopped on the computer, the button disappears", async (scene) => {
    const { t3, knob } = scene;
    await open(scene);
    await knob.down(600);
    t3.stopFromComputer("a");
    await knob.until("no button", ({ canStop }) => canStop === false);
    await knob.stay(2000);
    await knob.up();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);
    assert.deepEqual(t3.commands, []);
    // If the user retries it, T3 uses the same id and it can be stopped again.
    t3.work("a", null);
    t3.work("a", "run-1");
    await knob.until("the button comes back", ({ canStop }) => canStop === true);
    await knob.run(1000);
    await knob.hold(1300);
    assert.equal(await outcome(knob), "ok");
    assert.equal(t3.commands.length, 1);
  });

  scenario("an agent that has a question isn't stopped", async (scene) => {
    const { t3, knob } = scene;
    await open(scene);
    const shown = stopId(knob);
    await knob.down(600);
    t3.ask({ id: "a", kind: "command", prompt: "pnpm test", options: [{ decision: "accept" }] });
    await knob.until("it needs you", () => lastState(knob)?.waiting.length === 1);
    await knob.stay(2000);
    await knob.up();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);
    // A stop already sent when the question arrived.
    knob.forge({ type: "stop", responseId: 900, threadId: "t-a", stopId: shown });
    await knob.until("the bridge's rejection", () => knob.results.length === 1);
    assert.deepEqual(knob.results[0], { type: "result", responseId: 900, ok: false, code: "changed" });
    assert.deepEqual(t3.commands, []);
  });

  scenario("T3 drops halfway: the stop isn't repeated", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "drop";
    await open(scene);
    await knob.hold(1300);
    await knob.until("No confirmation", ({ toast }) => toast === "No confirmation");
    await knob.until("the bridge can send commands again", () => t3.isOpen);
    await knob.pass(1500);
    assert.deepEqual(knob.results, []);
    assert.equal(t3.commands.length, 1);
    assert.equal(knob.responses.length, 1);
  });

  scenario("the outcome of the stop arrives before the state", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "accept-update-first";
    await open(scene);
    const before = knob.received.length;
    await knob.hold(1300);
    await knob.until("the new state", () => knob.received.slice(before).some(({ type }) => type === "state"));
    const [first, second] = knob.received.slice(before);
    assert.ok(first?.type === "result" && first.ok);
    assert.ok(second?.type === "state" && second.threads[0]?.stopId === undefined);
  });
});
