/** Claude Code next to the others, from the finger to its hook: the same protections, and the first answer counts. */
import assert from "node:assert/strict";
import { describe } from "node:test";
import { bash } from "./fake-claude.ts";
import type { ClaudeAsk, FakeClaude } from "./fake-claude.ts";
import { command } from "./fake-codex.ts";
import type { Knob } from "./knob.ts";
import { lastState, open, outcome, scenario, waitingItem } from "./scene.ts";

const waiting = (knob: Knob) => lastState(knob)?.waiting ?? [];

/** A session asks, and the request has been on the screen long enough to be able to choose. */
async function show(claude: FakeClaude, knob: Knob, ask: ClaudeAsk = bash("pnpm test"), session = "a"): Promise<number> {
  const before = new Set(waiting(knob).map(({ requestId }) => requestId));
  const id = claude.ask(session, ask);
  const find = () => waiting(knob).find(({ requestId }) => requestId.startsWith(`claude:${session}:`) && !before.has(requestId));
  await knob.until("the request", () => find() !== undefined);
  await open(knob, find()?.requestId ?? "");
  return id;
}

describe("Claude Code", { concurrency: 6 }, () => {
  scenario("three programs together: each one receives only its own answers", async ({ t3, codex, claude, knob }) => {
    const options = [{ decision: "accept", label: "Approve" }, { decision: "decline", label: "Decline" }];
    t3.ask({ id: "t", kind: "command", prompt: "make", options });
    const codexId = codex.ask("c", command("cargo test"));
    const id = await show(claude, knob);
    await knob.until("all of them", () => waiting(knob).length === 3);
    const threads = lastState(knob)?.threads ?? [];
    // "Claude · Claude Code" would say nothing more.
    const origins = threads.map(({ origin, provider }) => [origin, provider]).toSorted();
    assert.deepEqual(origins, [["Claude Code", ""], ["Codex", ""], ["T3", "claude"]]);
    assert.equal(knob.screen.text, "pnpm test");
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(claude.commands, [{ id, decision: { behavior: "allow" } }]);
    assert.deepEqual([t3.commands, codex.commands], [[], []]);
    await open(knob, `codex:c:${codexId}`);
    await knob.choose("Cancel");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    await open(knob, "t");
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual([t3.commands.length, codex.commands.length, claude.commands.length], [1, 1, 1]);
  }, { withCodex: true, withClaude: true });

  scenario("Yes in the terminal with the finger down: the request disappears", async ({ claude, knob }) => {
    const id = await show(claude, knob);
    await knob.choose("Approve");
    await knob.down(60);
    claude.terminal(id, true);
    await knob.until("already answered", ({ view }) => view !== "request");
    await knob.up();
    await knob.pass(500);
    assert.equal(knob.responses.length, 0);
    assert.deepEqual(claude.commands, []);
  }, { withClaude: true });

  scenario("declining lets it continue, canceling stops it", async ({ claude, knob }) => {
    const first = await show(claude, knob);
    await knob.choose("Decline");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    const second = await show(claude, knob, bash("rm -rf build"));
    await knob.choose("Cancel");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    const message = "The user declined this request.";
    assert.deepEqual(claude.commands, [
      { id: first, decision: { behavior: "deny", message } },
      { id: second, decision: { behavior: "deny", message, interrupt: true } },
    ]);
  }, { withClaude: true });

  scenario("the knob doesn't offer Stop for a working session", async ({ claude, knob }) => {
    claude.work("a");
    await knob.until("working", () => lastState(knob)?.threads[0]?.status === "running");
    await knob.turn();
    await knob.run(400);
    await knob.tap();
    await knob.run(1000);
    assert.equal(knob.screen.thread, "claude:a");
    assert.notEqual(knob.screen.canStop, true);
    await knob.hold(2000);
    assert.equal(knob.responses.length, 0);
    knob.forge({ type: "stop", responseId: 900, threadId: "claude:a", stopId: "x" });
    await knob.until("the rejection", () => knob.results.length === 1);
    assert.equal(knob.results[0]?.code, "read_only");
  }, { withClaude: true });

  scenario("several questions come back with Claude Code's words", async ({ claude, knob }) => {
    const questions = [
      { question: "Which database?", header: "DB", multiSelect: false, options: [{ label: "PostgreSQL" }, { label: "SQLite" }] },
      { question: "Which checks?", header: "CI", multiSelect: true, options: [{ label: "Lint" }, { label: "Test" }, { label: "Types" }] },
    ];
    const id = await show(claude, knob, { tool: "AskUserQuestion", input: { questions } });
    await knob.choose("SQLite");
    await knob.tap();
    await knob.run(1000);
    for (const label of ["Types", "Lint"]) {
      await knob.choose(label);
      await knob.tap();
    }
    await knob.choose("confirm");
    await knob.tap();
    await knob.run(1000);
    await knob.choose("send");
    await (knob.screen.hold ? knob.hold(1300) : knob.tap());
    assert.equal(await outcome(knob), "ok");
    const answers = { "Which database?": "SQLite", "Which checks?": "Lint, Types" };
    assert.deepEqual(claude.commands, [{ id, decision: { behavior: "allow", updatedInput: { questions, answers } } }]);
  }, { withClaude: true });

  scenario("a truncated text can only be declined", async ({ claude, knob }) => {
    const id = await show(claude, knob, bash(`${"echo step; ".repeat(500)}rm -rf ~`));
    await knob.readAll();
    assert.equal((await knob.choose("Approve")).lock, "computer");
    await knob.tap();
    await knob.run(500);
    await knob.hold(1500);
    assert.equal(knob.responses.length, 0);
    const { requestId, threadId, revision } = waitingItem(knob, knob.screen.request ?? "");
    knob.forge({ type: "respond", responseId: 900, requestId, threadId, revision, decision: "accept" });
    await knob.until("the bridge's rejection", () => knob.results.length === 1);
    assert.equal(knob.results[0]?.code, "read_only");
    await knob.run(1000);
    await knob.choose("Decline");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(claude.commands.map(({ id, decision }) => [id, decision.behavior]), [[id, "deny"]]);
  }, { withClaude: true });

  scenario("what a subagent asks can be read, and is answered in the terminal", async ({ claude, knob }) => {
    const id = await show(claude, knob, { ...bash("make deploy"), isSubagent: true });
    assert.deepEqual([knob.screen.text, knob.screen.canAnswer, knob.screen.items], ["make deploy", false, 0]);
    await knob.turn();
    await knob.hold(2500);
    await knob.tap();
    assert.equal(knob.responses.length, 0);
    claude.terminal(id, true);
    await knob.until("closed", () => waiting(knob).length === 0);
    assert.deepEqual(claude.commands, []);
  }, { withClaude: true });

  scenario("random: at most one decision for every confirmation, and it is the one read", async ({ claude, knob, note }) => {
    let seed = Number(process.env.KNOB_E2E_SEED?.split(",")[0] ?? 7);
    note(`seed ${seed}`);
    const random = (limit: number) => (seed = (seed * 48_271) % 2_147_483_647) % limit;
    const asked = new Map<number, string>();
    // The gestures depend on the timing too: a run with few decisions goes on a little longer.
    for (let step = 0; step < 50 || (claude.commands.length <= 4 && step < 200); ++step) {
      const dice = random(10);
      const session = "abc"[random(3)] ?? "a";
      if (dice < 3 && !claude.pending.some(({ threadId }) => threadId === session)) {
        const text = `command ${step}`;
        asked.set(claude.ask(session, bash(text)), text);
      } else if (dice === 3) {
        const target = claude.pending[random(3)];
        if (target && !knob.screen.sending) claude.terminal(target.id, random(2) === 1);
      } else {
        if (knob.screen.view !== "request") await (knob.screen.view === "dial" ? knob.swipe("left") : knob.button());
        await knob.run(800);
        await knob.turn(1 + random(3));
        await knob.run(100 + random(500));
        await (knob.screen.hold ? knob.hold(1100 + random(300)) : knob.tap());
      }
      await knob.pass(random(150));
    }
    await knob.pass(1500);
    note(`${knob.responses.length} confirmations, ${claude.commands.length} decisions`);
    assert.ok(claude.commands.length > 4);
    // The decisions arrive in the order of the confirmations, but not every confirmation becomes a decision.
    let next = 0;
    for (const { id, decision } of claude.commands) {
      const name = decision.behavior === "allow" ? "accept" : decision.interrupt ? "cancel" : "decline";
      const index = knob.responses.findIndex((response, at) => at >= next && response.decision === name && knob.confirmed[at] === asked.get(id));
      assert.ok(index >= next, `no confirmation for ${asked.get(id)}`);
      next = index + 1;
    }
  }, { withClaude: true });
});
