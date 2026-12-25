/** The real Swift bridge, with a test configuration and port. */
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { generateKeyPairSync, randomBytes } from "node:crypto";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { ENVIRONMENT } from "./fake-t3.ts";
import type { FakeT3 } from "./fake-t3.ts";

export interface Bridge {
  url: string;
  key: string;
  log: string[];
  stop(): void;
}

/** A fake program without credentials: how to tell the bridge to connect it, and where to find it. */
export interface Program {
  args: string[];
  env: Record<string, string>;
  /** Before the bridge starts. `run` executes it with those arguments and gives back what it writes. */
  prepare?(run: (args: string[]) => string): void;
}

export const PERMISSIONS = ["orchestration:read", "orchestration:operate"];

/** `scopes`: the permissions of the T3 connection; null if they aren't written, which counts as incomplete. */
export async function startBridge(t3: FakeT3, scopes: string[] | null, programs: Program[] = []): Promise<Bridge> {
  const program = process.env.KNOB_BRIDGE;
  assert.ok(program, "KNOB_BRIDGE is missing: use npm test");
  const folder = mkdtempSync(join(tmpdir(), "agent-knob-e2e-"));
  const config = join(folder, "bridge.json");
  const key = randomBytes(24).toString("base64url");
  const contents = {
    knobPsk: key,
    t3: {
      url: t3.url,
      environmentId: ENVIRONMENT,
      privateKey: generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ format: "jwk" }),
      accessToken: t3.token,
      expiresAt: Date.now() + 3_600_000,
      ...(scopes ? { scopes } : {}),
    },
  };
  writeFileSync(config, JSON.stringify(contents), { mode: 0o600 });

  // Nothing else from the environment: neither the real configuration nor the app's port.
  const env = {
    PATH: process.env.PATH,
    AGENT_KNOB_CONFIG: config,
    KNOB_PORT: "0",
    T3_URL: t3.url,
    // Always: without them, the bridge would look for the user's real ones.
    HOME: folder,
    CODEX_HOME: join(folder, "codex"),
    CLAUDE_CONFIG_DIR: join(folder, "claude-config"),
    ...Object.assign({}, ...programs.map(({ env }) => env)),
  };
  for (const one of programs) one.prepare?.((args) => execFileSync(program, args, { env, encoding: "utf8" }));
  const child = spawn(program, programs.flatMap(({ args }) => args), { env, stdio: ["ignore", "ignore", "pipe"] });
  const log: string[] = [];
  const port = await new Promise<string>((resolve, reject) => {
    createInterface(child.stderr).on("line", (line) => {
      log.push(line);
      const port = /listening on port (\d+)/.exec(line)?.[1];
      if (port) resolve(port);
    });
    child.once("exit", (code) => reject(new Error(`the bridge closed (${code}): ${log.join("\n")}`)));
    child.once("error", reject);
  });
  return {
    // On ::1 only the bridge responds: on 127.0.0.1 macOS can give the same port number to a fake T3.
    url: `wss://[::1]:${port}`,
    key,
    log,
    stop() {
      child.kill();
      rmSync(folder, { recursive: true });
    },
  };
}
