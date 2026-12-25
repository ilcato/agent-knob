/**
 * A fake Claude Code (2.1.355): the `claude agents` command with the sessions, and the app's real hook, started
 * with the command that is in the settings. `terminal` plays the part of whoever is sitting at the terminal.
 */
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import type { ChildProcess } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Program } from "./bridge.ts";

export interface ClaudeAsk {
  tool: string;
  input: Record<string, unknown>;
  /** A subagent is asking: Claude Code opens the dialog only when the hook has finished. */
  isSubagent?: boolean;
}

interface Pending extends ClaudeAsk {
  id: number;
  session: string;
  hook: ChildProcess;
}

export const bash = (command: string): ClaudeAsk => ({ tool: "Bash", input: { command, description: "Test" } });

export class FakeClaude implements Program {
  readonly #folder = mkdtempSync(join(tmpdir(), "ak-"));
  readonly args = ["--claude"];
  readonly env = {
    CLAUDE_CONFIG_DIR: join(this.#folder, "config"),
    PATH: `${join(this.#folder, "bin")}:/usr/bin:/bin`,
  };
  /** The decisions that closed a dialog. */
  readonly commands: { id: number; decision: Record<string, unknown> }[] = [];
  readonly problems: string[] = [];
  readonly #sessions = new Map<string, string>();
  readonly #pending = new Map<number, Pending>();
  #nextId = 0;

  constructor() {
    mkdirSync(join(this.#folder, "bin"));
    mkdirSync(join(this.env.CLAUDE_CONFIG_DIR, "sessions"), { recursive: true });
    const program = join(this.#folder, "bin/claude");
    writeFileSync(program, `#!/bin/sh\n[ "$*" = "agents --json --all" ] || exit 9\ncat "$CLAUDE_CONFIG_DIR/agents"\n`);
    chmodSync(program, 0o755);
    this.#write();
  }

  prepare(run: (args: string[]) => string): void {
    writeFileSync(join(this.env.CLAUDE_CONFIG_DIR, "settings.json"), run(["--print-claude-hook"]));
  }

  clean(): void {
    for (const { hook } of this.#pending.values()) hook.kill();
    rmSync(this.#folder, { recursive: true, force: true });
  }

  get pending(): { id: number; threadId: string }[] {
    return [...this.#pending.values()].map(({ id, session }) => ({ id, threadId: session }));
  }

  work(session: string, status = "busy"): void {
    this.#sessions.set(session, status);
    this.#write();
  }

  /** A session asks. Without subagents it can wait for only one at a time. */
  ask(session: string, ask: ClaudeAsk): number {
    const id = this.#nextId++;
    const settings = JSON.parse(readFileSync(join(this.env.CLAUDE_CONFIG_DIR, "settings.json"), "utf8"));
    const { command } = settings.hooks.PermissionRequest[0].hooks[0];
    const hook = spawn("/bin/sh", ["-c", command], { env: { CLAUDE_CODE_ENTRYPOINT: "cli" }, stdio: ["pipe", "pipe", "inherit"] });
    this.#pending.set(id, { ...ask, id, session, hook });
    let output = "";
    hook.stdout.on("data", (data) => (output += data));
    hook.on("close", (code) => this.#hookEnded(id, code, output));
    const agent = ask.isSubagent ? { agent_id: "a1", agent_type: "general-purpose" } : {};
    const input = { session_id: session, cwd: "/work/shop", ...agent, hook_event_name: "PermissionRequest", tool_name: ask.tool, tool_input: ask.input };
    hook.stdin.end(JSON.stringify(input));
    this.work(session, ask.isSubagent ? "busy" : "waiting");
    return id;
  }

  /** Whoever is at the terminal answers. With "Yes" Claude Code doesn't close the hook. */
  terminal(id: number, isAccepted: boolean): void {
    const ask = this.#pending.get(id);
    if (!ask) return;
    this.#pending.delete(id);
    if (!isAccepted) ask.hook.kill();
    this.work(ask.session, isAccepted ? "busy" : "idle");
  }

  #hookEnded(id: number, code: number | null, output: string): void {
    const ask = this.#pending.get(id);
    if (!output) {
      if (code) this.problems.push(`the hook ended with ${code}`);
      if (ask?.isSubagent) this.work(ask.session, "waiting");
      return;
    }
    // A late decision has no effect.
    if (!ask) return;
    this.#pending.delete(id);
    const { hookSpecificOutput } = JSON.parse(output);
    assert.equal(hookSpecificOutput.hookEventName, "PermissionRequest");
    this.commands.push({ id, decision: hookSpecificOutput.decision });
    this.work(ask.session, hookSpecificOutput.decision.interrupt ? "idle" : "busy");
  }

  #write(): void {
    const sessions = [...this.#sessions].map(([sessionId, status]) => ({
      pid: process.pid,
      cwd: "/work/shop",
      kind: "interactive",
      startedAt: 1_798_208_875_693,
      sessionId,
      name: `Task ${sessionId}`,
      status,
      ...(status === "waiting" ? { waitingFor: "permission prompt" } : {}),
    }));
    const file = join(this.env.CLAUDE_CONFIG_DIR, "agents");
    writeFileSync(`${file}.tmp`, JSON.stringify(sessions));
    renameSync(`${file}.tmp`, file);
    writeFileSync(join(this.env.CLAUDE_CONFIG_DIR, "sessions/1.json"), String(Date.now()));
  }
}
