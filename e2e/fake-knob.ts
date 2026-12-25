/**
 * Fake knob: it connects to a test bridge like the firmware and prints what it receives.
 * Usage, with the same variables as the bridge: AGENT_KNOB_CONFIG=<file> KNOB_PORT=<port> npm run knob
 */
import { readFileSync } from "node:fs";
import { WebSocket } from "ws";
import { clientTls } from "./knob-tls.ts";
import { PROTOCOL_VERSION } from "./protocol.ts";
import type { BridgeMessage } from "./protocol.ts";

const { AGENT_KNOB_CONFIG, KNOB_PORT } = process.env;
if (!AGENT_KNOB_CONFIG || !KNOB_PORT) throw new Error("set AGENT_KNOB_CONFIG and KNOB_PORT, as for the bridge");
const { knobPsk } = JSON.parse(readFileSync(AGENT_KNOB_CONFIG, "utf8")) as { knobPsk: string };
const socket = new WebSocket(`wss://127.0.0.1:${KNOB_PORT}`, clientTls(knobPsk));

socket.on("open", () =>
  socket.send(
    JSON.stringify({
      type: "hello",
      protocol: PROTOCOL_VERSION,
      device: "fake-knob",
      firmware: "0",
    }),
  ),
);
socket.on("message", (data) => {
  const message = JSON.parse(String(data)) as BridgeMessage;
  if (message.type !== "state") {
    console.log(JSON.stringify(message));
    return;
  }
  console.log(`state (${String(data).length} characters), source: ${message.source}`);
  for (const { status, unread, provider, origin, project, title } of message.threads) {
    const agent = origin ? `${provider} (${origin})` : provider;
    console.log(`  [${status}${unread ? "*" : ""}] ${agent} · ${project} · ${title}`);
  }
  for (const item of message.waiting) {
    const text = (item.type === "approval" ? item.summary : item.questions[0]?.question) || "(no text)";
    const choices =
      item.type === "approval"
        ? item.options.map(({ label, decision }) => label ?? decision)
        : (item.questions[0]?.options ?? []).map(({ label }) => label);
    console.log(`  → ${item.type}: ${text}`);
    console.log(`    ${choices.join(" | ")}`);
  }
});
socket.on("close", (code, reason) => console.log(`closed: ${code} ${reason}`));
socket.on("error", (error) => console.error(error.message));
