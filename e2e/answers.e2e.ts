/** Answers to approvals and questions, from the finger to T3. */
import assert from "node:assert/strict";
import { describe } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import type { Ask, Behavior, FakeT3 } from "./fake-t3.ts";
import { lastState, outcome, scenario, show, waitingItem } from "./scene.ts";
import type { Scene } from "./scene.ts";

const APPROVE = { decision: "accept", label: "Approve" };
const ALWAYS = { decision: "acceptAlways", label: "Always allow", warning: "Applies to every similar command" };
const DECLINE = { decision: "decline", label: "Decline" };
const command = (id: string, prompt: string): Ask => ({
  id,
  kind: "command",
  prompt,
  options: [APPROVE, ALWAYS, DECLINE],
});

/** Random numbers, always the same for the same seed. */
function randomizer(seed: number): (limit: number) => number {
  return (limit) => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) % limit;
  };
}

/** Random gestures, while requests appear, change and are resolved elsewhere. */
async function play({ t3, knob }: Scene, random: (limit: number) => number, steps: number): Promise<void> {
  const behaviors: Behavior[] = ["accept", "accept", "accept", "accept-update-first", "refuse", "resolved-elsewhere"];
  let count = 0;
  const change = () => {
    // Between the bridge's last check and the command not even T3 can protect: that isn't tested here.
    if (knob.screen.sending) return;
    const announce = random(10) < 6;
    const id = t3.pending[random(3)];
    t3.behavior = behaviors[random(behaviors.length)] ?? "accept";
    if (id === undefined) {
      t3.ask(command(`r${++count}`, `command ${count}`), { announce });
    } else if (random(3) === 0) {
      t3.resolve(id, { announce });
    } else {
      t3.ask(command(id, `command ${++count}`), { announce });
    }
  };
  for (let step = 0; step < steps; ++step) {
    const dice = random(100);
    if (dice < 60) {
      // Someone who wants to answer: opens a request, chooses and confirms, and meanwhile T3 can change.
      if (knob.screen.view !== "request") {
        await (knob.screen.view === "dial" ? knob.swipe("left") : knob.button());
        await knob.run(800);
      }
      await knob.turn(1 + random(3));
      await knob.run(100 + random(500));
      if (random(4) === 0) change();
      if (random(4) === 0) await knob.pass(random(300));
      await (knob.screen.hold ? knob.hold(1100 + random(300)) : knob.tap());
    } else if (dice < 68) {
      await knob.turn(random(2) ? 1 + random(3) : -1 - random(2));
      await (random(2) ? knob.tap() : knob.hold(200 + random(1500)));
    } else if (dice < 74) {
      await knob.swipe((["left", "right", "up", "down"] as const)[random(4)] ?? "left");
    } else if (dice < 77) {
      await knob.disconnect();
      await knob.pass(random(100));
      await knob.connect();
    } else {
      change();
    }
    await knob.pass(random(3) ? random(40) : random(300));
  }
}

function decisions(t3: FakeT3) {
  return t3.commands.map(({ threadId, requestId, decision }) => [threadId, requestId, decision]);
}

describe("answers from the knob to T3", { concurrency: 6 }, () => {
  scenario("a tap approves, only once", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    assert.equal(knob.screen.text, "pnpm test");
    assert.deepEqual((await knob.choose("Approve")).hold, false);
    await knob.tap();
    await knob.until("Sent", ({ view }) => view === "sent");
    assert.equal(await outcome(knob), "ok");
    await knob.pass(1500);
    await knob.run(10_000);
    assert.deepEqual(decisions(t3), [["t-a", "a", "accept"]]);
    assert.equal(knob.responses.length, 1);
    assert.equal(lastState(knob)?.waiting.length, 0);
  });

  scenario("a risky option requires a long press", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    assert.equal((await knob.choose("Always allow")).hold, true);
    await knob.tap();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);
    // It is sent while the finger is still down, and keeping it down doesn't send any more.
    await knob.run(1000);
    await knob.down(1300);
    assert.equal(knob.responses.length, 1);
    await knob.stay(3000);
    await knob.up();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(decisions(t3), [["t-a", "a", "acceptAlways"]]);
  });

  scenario("an interrupted press sends nothing", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Always allow");
    for (const ms of [300, 700, 1100]) {
      await knob.hold(ms);
      await knob.pass(300);
    }
    assert.equal(knob.screen.item, "Always allow");
    assert.equal(knob.responses.length, 0);
    assert.deepEqual(t3.commands, []);
  });

  scenario("a multiple choice arrives with T3's values", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, {
      id: "q",
      kind: "user_input",
      fromSubagent: true,
      questions: [
        {
          id: "Which checks should I add to the \"CI\"?",
          header: "Checks",
          question: "Which checks should I add to the \"CI\"?",
          multiSelect: true,
          minSelections: 2,
          options: [{ label: "Lint", value: "lint" }, { label: " Tests " }, { label: "Types", value: "types" }].map(
            (option) => ({ ...option, value: option.value ?? option.label.trim() }),
          ),
        },
      ],
    });
    const item = waitingItem(knob, "q");
    assert.ok(item.type === "question");
    assert.deepEqual(item.questions.map(({ id }) => id), ["q1"]);
    await knob.choose("Lint");
    await knob.tap();
    await knob.choose("confirm");
    await knob.tap();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0, "a single choice is not enough");
    await knob.choose("Types");
    await knob.tap();
    await knob.choose("confirm");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(knob.responses[0]?.answers, { q1: ["Lint", "Types"] });
    // The request comes from a subagent: the command goes to its thread, not to the one shown.
    assert.deepEqual(
      t3.commands.map(({ threadId, answers }) => [threadId, answers]),
      [["t-q-sub", { "Which checks should I add to the \"CI\"?": ["lint", "types"] }]],
    );
  });

  scenario("several questions, with a summary and long ids", async (scene) => {
    const { t3, knob } = scene;
    const long = (start: string) => `${start} ${"is café déjà vu naïve, André? ".repeat(20)}`;
    const options = [{ label: "Café" }, { label: "Bar" }];
    const questions = ["One:", "Two:", "Three:"].map((start) => ({
      id: long(start),
      header: start,
      question: long(start),
      options,
    }));
    await show(scene, { id: "q", kind: "user_input", questions });
    for (const [index, label] of ["Café", "Bar", "Café"].entries()) {
      assert.equal(knob.screen.question, index);
      await knob.choose(label);
      await knob.tap();
      await knob.run(1000);
    }
    assert.equal(knob.responses.length, 0, "it still has to be submitted from the summary");
    await knob.choose("send");
    await (knob.screen.hold ? knob.hold(1300) : knob.tap());
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(knob.responses[0]?.answers, { q1: "Café", q2: "Bar", q3: "Café" });
    assert.deepEqual(
      t3.commands.map(({ answers }) => answers),
      [{ [long("One:")]: "Café", [long("Two:")]: "Bar", [long("Three:")]: "Café" }],
    );
  });

  scenario("the longest possible answer arrives whole", async (scene) => {
    const { t3, knob } = scene;
    const options = Array.from({ length: 8 }, (_, i) => ({ label: `${i} ${"😀".repeat(158)}`, value: `v${i}` }));
    const questions = [1, 2, 3, 4].map((n) => ({
      id: `question ${n}`,
      header: `Q${n}`,
      question: `Which ones, for number ${n}?`,
      options,
      multiSelect: true,
    }));
    await show(scene, { id: "q", kind: "user_input", questions });
    for (const _ of questions) {
      for (const { label } of options) {
        await knob.choose(label);
        await knob.tap();
      }
      await knob.choose("confirm");
      await knob.tap();
      await knob.run(1000);
    }
    await knob.choose("send");
    await (knob.screen.hold ? knob.hold(1300) : knob.tap());
    assert.ok(Buffer.byteLength(JSON.stringify(knob.responses[0])) > 20_000);
    assert.equal(await outcome(knob), "ok");
    const all = options.map(({ value }) => value);
    assert.deepEqual(t3.commands[0]?.answers, Object.fromEntries(questions.map(({ id }) => [id, all])));
  });

  scenario("a long command is read, a tap goes back and it is approved only once", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", `pnpm test ${"--filter api ".repeat(30)}`));
    assert.notEqual((await knob.choose("Approve")).lock, "open");
    await knob.tap();
    assert.equal(knob.screen.view, "detail");
    await knob.turn(30);
    await knob.run(500); // right after a detent the tap doesn't count
    // Extra taps don't confirm, don't postpone and don't reopen the text.
    for (let i = 0; i < 4; ++i) {
      await knob.tap();
      assert.deepEqual([knob.screen.view, knob.screen.focus], ["request", 0]);
    }
    await knob.run(800);
    assert.equal(knob.responses.length, 0);
    assert.equal((await knob.choose("Approve")).lock, "open");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(decisions(t3), [["t-a", "a", "accept"]]);
  });

  scenario("a truncated text can only be declined", async (scene) => {
    const { t3, knob } = scene;
    const cut = (id: string): Ask => ({
      ...command(id, `Run the hooks of the repository?\n${"echo step; ".repeat(500)}rm -rf ~`),
      kind: "mcp-elicitation",
    });
    await show(scene, cut("a"));
    for (const isRead of [false, true]) {
      if (isRead) await knob.readAll();
      for (const label of ["Approve", "Always allow"]) {
        assert.equal((await knob.choose(label)).lock, "computer");
        await knob.tap();
        await knob.run(500);
        await knob.hold(1500);
        await knob.run(1000);
      }
    }
    assert.equal(knob.responses.length, 0);
    // Even if the knob got it wrong, the bridge doesn't forward it.
    const { requestId, threadId, revision } = waitingItem(knob, "a");
    knob.forge({ type: "respond", responseId: 900, requestId, threadId, revision, decision: "accept" });
    await knob.until("the bridge's rejection", () => knob.results.length === 1);
    assert.deepEqual(knob.results[0], { type: "result", requestId, responseId: 900, ok: false, code: "read_only" });
    assert.deepEqual(t3.commands, []);

    assert.equal((await knob.choose("Decline")).lock, "open");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(decisions(t3), [["t-a", "a", "decline"]]);
  });

  scenario("a request that changes under the finger must be read again", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Always allow");
    await knob.down(600);
    t3.ask(command("a", "pnpm publish"));
    for (let i = 0; i < 200 && knob.screen.text !== "pnpm publish"; ++i) {
      await sleep(10);
      await knob.run(0);
    }
    assert.equal(knob.screen.text, "pnpm publish");
    assert.equal(knob.screen.toast, "Changed: read again");
    await knob.stay(3000);
    await knob.up();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);
    assert.equal(knob.screen.focus, 0);

    await knob.run(1000);
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(decisions(t3), [["t-a", "a", "accept"]]);
  });

  scenario("a request changed an instant earlier isn't approved", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    t3.ask(command("a", "pnpm publish"), { announce: false });
    await knob.tap();
    assert.equal(await outcome(knob), "changed");
    await knob.until("the new text", ({ text }) => text === "pnpm publish");
    assert.equal(knob.screen.toast, "Changed: read again");
    assert.equal(knob.screen.focus, 0);
    assert.deepEqual(t3.commands, []);

    await knob.run(1000);
    await knob.choose("Decline");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.deepEqual(decisions(t3), [["t-a", "a", "decline"]]);
  });

  scenario("a request resolved on the computer disappears", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Always allow");
    await knob.down(600);
    t3.resolve("a");
    await knob.until("already answered", ({ view }) => view !== "request");
    await knob.stay(2000);
    await knob.up();
    await knob.pass(300);
    assert.equal(knob.responses.length, 0);
    assert.deepEqual(t3.commands, []);
  });

  scenario("a request resolved an instant earlier isn't answered", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    t3.resolve("a", { announce: false });
    await knob.tap();
    assert.equal(await outcome(knob), "resolved");
    assert.equal(knob.screen.view, "resolved");
    await knob.until("the state without the request", () => lastState(knob)?.waiting.length === 0);
    assert.deepEqual(t3.commands, []);
  });

  scenario("of two answers the first to reach T3 wins", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "resolved-elsewhere";
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "resolved");
    assert.equal(knob.screen.view, "resolved");
    assert.equal(t3.commands.length, 1);
  });

  scenario("if T3 rejects it you can try again, but only with another gesture", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "refuse";
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "error");
    assert.equal(knob.screen.toast, "Not sent: try again");
    await knob.pass(1500);
    assert.equal(t3.commands.length, 1);
    t3.behavior = "accept";
    await knob.run(1000);
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.equal(t3.commands.length, 2);
  });

  scenario("T3 drops halfway: no outcome, and no repetition", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "drop";
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    await knob.tap();
    await knob.until("the command reaches T3", () => t3.commands.length === 1);
    assert.equal(knob.screen.sending, true);
    await knob.until("No confirmation", ({ toast }) => toast === "No confirmation");
    assert.deepEqual(knob.results, []);
    // The connection comes back: the earlier answer must not be sent again.
    await knob.until("the bridge can answer again", () => t3.isOpen);
    await knob.pass(1500);
    assert.equal(t3.commands.length, 1);

    t3.behavior = "accept";
    await knob.until("it can be answered", ({ canAnswer }) => canAnswer === true);
    await knob.run(1000);
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "ok");
    assert.equal(knob.responses.length, 2);
    assert.equal(t3.commands.length, 2);
  });

  scenario("T3 executes but drops before saying so", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "accept-then-drop";
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    await knob.tap();
    await knob.until("the request disappears", ({ view, sending }) => view !== "request" && !sending);
    await knob.until("the bridge can answer again", () => t3.isOpen);
    await knob.pass(1000);
    assert.deepEqual(knob.results, []);
    assert.deepEqual(decisions(t3), [["t-a", "a", "accept"]]);
  });

  scenario("with T3 off nothing is sent, not even when it comes back", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    // The finger lands at the same time as the drop: what counts is the order in which the bridge notices.
    await Promise.all([t3.stop(), knob.tap()]);
    await knob.until("T3 isn't responding", () => lastState(knob)?.source === "offline");
    assert.equal(lastState(knob)?.sourceName, "T3 Code");
    if (knob.responses.length > 0) {
      await knob.until("the wait ends", ({ sending }) => !sending);
      assert.notEqual(knob.results.at(-1)?.ok, true);
    }
    const before = knob.responses.length;
    await knob.run(1000);
    assert.equal(knob.screen.canAnswer ?? false, false);
    await knob.turn();
    await knob.tap();
    await knob.hold(1500);
    assert.equal(knob.responses.length, before);

    await t3.start();
    await knob.until("T3 comes back", () => lastState(knob)?.source === "online" && t3.isOpen, 20_000);
    await knob.pass(1500);
    assert.deepEqual(t3.commands, []);
  });

  scenario("an answer held up for too long isn't sent", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    t3.detailsDelay = 3500;
    await knob.tap();
    assert.equal(await outcome(knob), "offline");
    assert.equal(knob.screen.toast, "Not sent: T3 is off");
    await knob.pass(2000);
    assert.deepEqual(t3.commands, []);
  });

  scenario("the outcome arrives before the state, even if T3 does the opposite", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "accept-update-first";
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    const before = knob.received.length;
    await knob.tap();
    const views = new Set<string>();
    await knob.until("the state without the request", ({ view }) => {
      views.add(view);
      return knob.received.slice(before).some((message) => message.type === "state");
    });
    await knob.pass(300);
    views.add(knob.screen.view);
    const [first, second] = knob.received.slice(before);
    assert.ok(first?.type === "result" && first.ok);
    assert.ok(second?.type === "state" && second.waiting.length === 0);
    assert.ok(views.has("sent") && !views.has("resolved"), [...views].join(", "));
    assert.equal(t3.commands.length, 1);
  });

  for (const scopes of [null, ["orchestration:read"], ["orchestration:operate"]]) {
    scenario(
      `with an incomplete connection (${scopes ?? "an earlier one"}) nothing is shown and nothing is sent`,
      async (scene) => {
        const { t3, knob } = scene;
        t3.ask(command("a", "pnpm test"));
        t3.work("b", "run-1");
        await knob.run(3000);
        assert.deepEqual(lastState(knob), {
          type: "state", source: "unpaired", sourceName: "T3 Code", threads: [], waiting: [],
        });
        assert.equal(knob.screen.view, "dial");
        for (let i = 0; i < 4; ++i) {
          await knob.turn();
          await knob.tap();
          await knob.run(500);
          await knob.hold(1500);
        }
        assert.equal(knob.responses.length, 0);
        // Not even if the knob remembered something.
        knob.forge({ type: "respond", responseId: 900, requestId: "a", threadId: "t-a", revision: "x", decision: "accept" });
        knob.forge({ type: "stop", responseId: 901, threadId: "t-b", stopId: "x" });
        await knob.until("the bridge's rejections", () => knob.results.length === 2);
        assert.ok(knob.results.every(({ ok }) => !ok));
        assert.equal(t3.isOpen, false);
        assert.deepEqual(t3.commands, []);
      },
      { scopes },
    );
  }

  scenario("the connection removed in T3 while choosing: nothing is sent", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Always allow");
    await knob.down(600);
    t3.revoke();
    await knob.until("it must be connected again", () => lastState(knob)?.source === "unpaired");
    assert.equal(lastState(knob)?.sourceName, "T3 Code");
    await knob.stay(2000);
    await knob.up();
    await knob.run(1000);
    await knob.turn();
    await knob.tap();
    await knob.hold(1500);
    assert.equal(knob.responses.length, 0);
    assert.deepEqual(t3.commands, []);
  });

  scenario("T3 denies the permission on confirmation: an error, and its agents disappear", async (scene) => {
    const { t3, knob } = scene;
    t3.behavior = "unauthorized";
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    await knob.tap();
    assert.equal(await outcome(knob), "read_only");
    await knob.until("it must be connected again", () => lastState(knob)?.source === "unpaired");
    const { sourceName, threads, waiting } = lastState(knob) ?? {};
    assert.deepEqual([sourceName, threads, waiting], ["T3 Code", [], []]);
    await knob.until("back to the Dial", ({ view }) => view === "dial");
    // The request is still waiting on the computer: it must not look resolved.
    assert.notEqual(knob.screen.toast, "Already answered");
    await knob.pass(2500);
    assert.equal(t3.isOpen, false);
    assert.equal(t3.commands.length, 1);
    assert.deepEqual(t3.pending, ["a"]);
  });

  const seeds = process.env.KNOB_E2E_SEED?.split(",").map(Number) ?? [1, 2, 3, 4];
  for (const seed of seeds) {
    scenario(`random gestures, seed ${seed}`, async (scene) => {
      const { t3, knob } = scene;
      await play(scene, randomizer(seed), 100);
      await knob.until("the wait is over", ({ sending }) => !sending);
      // Every command is a single confirmation, with the same decision and the same text read on the screen.
      const confirmations = knob.responses.map(({ requestId, decision }, index) =>
        [requestId, decision, knob.confirmed[index]].join(" "),
      );
      for (const [index, { requestId, decision }] of t3.commands.entries()) {
        const sent = confirmations.indexOf([requestId, decision, t3.prompts[index]].join(" "));
        assert.ok(sent >= 0, `no confirmation for the command ${JSON.stringify(t3.commands[index])}`);
        confirmations.splice(0, sent + 1);
      }
      const codes = Map.groupBy(knob.results, ({ ok, code }) => (ok ? "ok" : code));
      const summary = [...codes].map(([code, results]) => `${results.length} ${code}`).join(", ");
      scene.note(`${knob.responses.length} confirmations, ${t3.commands.length} commands; outcomes: ${summary}`);
      assert.ok(t3.commands.length >= 5, "too few commands to say anything");
    });
  }

  scenario("if the Wi-Fi drops halfway, the answer isn't repeated", async (scene) => {
    const { t3, knob } = scene;
    await show(scene, command("a", "pnpm test"));
    await knob.choose("Approve");
    t3.detailsDelay = 500;
    await knob.tap();
    await sleep(200);
    assert.equal(knob.results.length, 0);
    await knob.disconnect();
    await knob.until("the command reaches T3", () => t3.commands.length === 1);
    assert.equal(knob.screen.sending, false);
    await knob.connect();
    await knob.until("the new state", () => lastState(knob)?.waiting.length === 0);
    await knob.pass(1000);
    assert.equal(knob.responses.length, 1);
    assert.deepEqual(decisions(t3), [["t-a", "a", "accept"]]);
  });
});
