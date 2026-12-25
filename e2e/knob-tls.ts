/**
 * The knob's side of the encrypted connection, with the same choices as firmware/main/bridge_client.c:
 * TLS 1.2 with a pre-shared key (PSK), without certificates. The reasons are in docs/protocol.md.
 */
import type { ConnectionOptions } from "node:tls";

/** Travels unencrypted in the handshake: it says which key to use, it is not a secret. */
const PSK_IDENTITY = "agent-knob";

const SUITE = {
  ciphers: "ECDHE-PSK-CHACHA20-POLY1305",
  minVersion: "TLSv1.2",
  maxVersion: "TLSv1.2",
} as const;

export function clientTls(key: string): ConnectionOptions {
  return {
    ...SUITE,
    servername: PSK_IDENTITY,
    pskCallback: () => ({ identity: PSK_IDENTITY, psk: Buffer.from(key) }),
    // There is no certificate to check: the bridge identifies itself with the key.
    checkServerIdentity: () => undefined,
  };
}
