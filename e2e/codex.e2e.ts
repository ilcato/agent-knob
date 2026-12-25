/** Codex next to T3, from the finger to its service: the same protections, and the first answer counts. */
import assert from "node:assert/strict";
import { describe } from "node:test";
import { command } from "./fake-codex.ts";
import type { FakeCodex } from "./fake-codex.ts";
import type { Knob } from "./knob.ts";
import { lastState, open, outcome, scenario, waitingItem } from "./scene.ts";

const requestId = (threadId: string, id: number) => `codex:${threadId}:${id}`;

/** A Codex agent asks, and the request has been on the screen long enough to be able to choose. */
async function show(codex: FakeCodex, knob: Knob, ask = command("pnpm test"), threadId = "a"): Promise<number> {
  const id = codex.ask(threadId, ask);
  await open(knob, requestId(threadId, id));
  return id;
}

describe("Codex", { concurrency: 6 }, () => {
  scenario("T3 and Codex together: each one receives only its own answers", async ({ t3, codex, knob }) => {
    const options = [{ decision: "accept", label: "Approve" }, { decision: "decline", label: "Decline" }];
    t3.ask({ id: "t", kind: "command", prompt: "make", options });
    const id = await show(codex, knob);
    await knob.until("both of them", () => lastState(knob)?.waiting.length === 2);
    const { threads = [] } = lastState(knob) ?? {};
    // "Codex · Codex" would say nothing more.
    assert.deepEqual(threads.map(({ origin, provider }) => [origin, provider]).toSorted(), [["Codex", ""], ["T3", "claude"]]);
    assert.equal(knob.screen.text, "pnpm test");
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(codex.commands, [{ id, result: { decision: "accept" } }]);
    assert.deepEqual(t3.commands, []);
    await open(knob, "t");
    await knob.choose("Decline");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(t3.commands.map(({ requestId, decision }) => [requestId, decision]), [["t", "decline"]]);
    assert.equal(codex.commands.length, 1);
    // The bridge doesn't keep the session busy.
    await knob.until("it leaves the session", () => codex.followed.length === 0);
  }, { withCodex: true });

  scenario("if the terminal answers the request disappears, even with the finger down", async ({ codex, knob }) => {
    const id = await show(codex, knob);
    assert.equal((await knob.choose("Always allow")).hold, true);
    await knob.down(600);
    codex.terminal(id, "accept");
    await knob.until("already answered", ({ view }) => view !== "request");
    await knob.stay(2000);
    await knob.up();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);
    assert.deepEqual(codex.commands, []);
  }, { withCodex: true });

  scenario("if the terminal answers an instant earlier, the knob says so", async ({ codex, knob }) => {
    await show(codex, knob);
    codex.terminalFirst = "cancel";
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "resolved");
    assert.deepEqual(codex.commands, []);
  }, { withCodex: true });

  scenario("a rule that applies from here on can be read, and requires a long press", async ({ codex, knob }) => {
    const id = await show(codex, knob, command("pnpm test --filter api"));
    const item = waitingItem(knob, requestId("a", id));
    assert.ok(item.type === "approval");
    assert.deepEqual(item.options[1], { decision: "acceptAlways", warning: "pnpm test" });
    await knob.choose("Always allow");
    await knob.tap();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);
    await knob.run(1000);
    await knob.hold(1300);
    assert.equal(await outcome(knob), "ok");
    const decision = { acceptWithExecpolicyAmendment: { execpolicy_amendment: ["pnpm", "test"] } };
    assert.deepEqual(codex.commands, [{ id, result: { decision } }]);
  }, { withCodex: true });

  scenario("a command that starts from another folder says so", async ({ codex, knob }) => {
    const id = await show(codex, knob, command("rm -rf build", "/elsewhere"));
    const item = waitingItem(knob, requestId("a", id));
    assert.ok(item.type === "approval");
    assert.deepEqual([item.summary, item.detail], ["rm -rf build", "cwd: /elsewhere\nrm -rf build"]);
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(codex.commands, [{ id, result: { decision: "accept" } }]);
  }, { withCodex: true });

  scenario("a long edit can only be declined", async ({ codex, knob }) => {
    const diff = "line\n".repeat(2000);
    const changes = [{ path: "/work/shop/a.txt", kind: { type: "add" }, diff }];
    const id = await show(codex, knob, { method: "item/fileChange/requestApproval", params: {}, changes });
    await knob.readAll();
    assert.equal((await knob.choose("Approve")).lock, "computer");
    await knob.tap();
    await knob.run(500);
    await knob.hold(1500);
    assert.equal(knob.responses.length, 0);
    const { requestId: request, threadId, revision } = waitingItem(knob, requestId("a", id));
    knob.forge({ type: "respond", responseId: 900, requestId: request, threadId, revision, decision: "accept" });
    await knob.until("the bridge's rejection", () => knob.results.length === 1);
    assert.equal(knob.results[0]?.code, "read_only");
    await knob.run(1000);
    await knob.choose("Cancel");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(codex.commands, [{ id, result: { decision: "cancel" } }]);
  }, { withCodex: true });

  scenario("a question is answered with an option", async ({ codex, knob }) => {
    const options = [{ label: "PostgreSQL", description: "Same as today" }, { label: "SQLite", description: "A single file" }];
    const questions = [{ id: "db", header: "Database", question: "Which one?", isOther: true, isSecret: false, options }];
    const id = await show(codex, knob, { method: "item/tool/requestUserInput", params: { questions, isBlocking: true } });
    await knob.choose("SQLite");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(codex.commands, [{ id, result: { answers: { db: { answers: ["SQLite"] } } } }]);
  }, { withCodex: true });

  scenario("the run shown is stopped, not the one that began an instant earlier", async ({ codex, knob }) => {
    codex.work("a");
    const stopId = () => lastState(knob)?.threads.find(({ id }) => id === "codex:a")?.stopId;
    await knob.until("working", () => stopId() !== undefined);
    await knob.turn();
    await knob.run(400);
    await knob.tap();
    await knob.run(1000);
    assert.equal(knob.screen.canStop, true);
    codex.work("a", "turn-2", { announce: false });
    const before = stopId();
    await knob.hold(1300);
    assert.equal(await outcome(knob), "changed");
    assert.deepEqual(codex.commands, []);
    await knob.until("the new run", () => ![undefined, before].includes(stopId()));
    await knob.run(1500);
    await knob.hold(1300);
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(codex.commands, [{ stop: "turn-2" }]);
  }, { withCodex: true });

  scenario("if the service closes, T3 continues and nothing looks resolved", async ({ t3, codex, knob }) => {
    t3.work("t", "run-1");
    await knob.until("T3 working", () => lastState(knob)?.threads.length === 1);
    await show(codex, knob);
    await knob.choose("Approve");
    codex.stop();
    await knob.pass(500);
    assert.equal(knob.screen.view, "request");
    await knob.tap();
    assert.equal(await outcome(knob), "offline");
    assert.equal(knob.screen.toast, "Not sent: Codex is off");
    assert.equal(lastState(knob)?.source, "online");
    assert.deepEqual(codex.commands, []);
  }, { withCodex: true });

  scenario("random: at most one answer for every confirmation, and it is the one read", async ({ codex, knob, note }) => {
    let seed = Number(process.env.KNOB_E2E_SEED?.split(",")[0] ?? 7);
    note(`seed ${seed}`);
    const random = (limit: number) => (seed = (seed * 48_271) % 2_147_483_647) % limit;
    const asked = new Map<number, string>();
    // The gestures depend on the timing too: a run with few decisions goes on a little longer.
    for (let step = 0; step < 60 || (codex.commands.length <= 5 && step < 240); ++step) {
      const dice = random(10);
      if (dice < 3 && codex.pending.length < 3) {
        const text = `command ${step}`;
        asked.set(codex.ask("abc"[random(3)] ?? "a", command(text)), text);
      } else if (dice === 3) {
        const target = codex.pending[random(3)];
        if (target && !knob.screen.sending) codex.terminal(target.id, random(2) ? "accept" : "cancel");
      } else {
        if (knob.screen.view !== "request") await (knob.screen.view === "dial" ? knob.swipe("left") : knob.button());
        await knob.run(800);
        await knob.turn(1 + random(3));
        await knob.run(100 + random(500));
        await (knob.screen.hold ? knob.hold(1100 + random(300)) : knob.tap());
      }
      await knob.pass(random(80));
    }
    await knob.pass(1500);
    note(`${knob.responses.length} confirmations, ${codex.commands.length} answers`);
    assert.ok(codex.commands.length > 5);
    for (const { id = -1, result } of codex.commands) {
      const index = knob.responses.findIndex(({ requestId }) => String(requestId).endsWith(`:${id}`));
      const decision = (result as { decision: unknown }).decision;
      assert.equal(knob.confirmed[index], asked.get(id));
      assert.equal(typeof decision === "string" ? decision : "acceptAlways", knob.responses[index]?.decision);
    }
  }, { withCodex: true });
});
