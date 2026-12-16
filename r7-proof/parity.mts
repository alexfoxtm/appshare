// Cross-language grammar parity: the native address/endpoint projection and
// the Settings parser must accept exactly the same strings, or a fact native
// emits is silently lost on the way to the UI.
//
// Run from this worktree after building the checkers:
//   swiftc -o r7-proof/addr-check \
//     apps/mobile/modules/appshare-network/ios/HomePathStatus.swift r7-proof/addr/main.swift
//   node r7-proof/parity.mts
//
// All inputs are synthetic and offline.

import { execFileSync } from "node:child_process";

import { createAppShareNetworkManagement } from "../apps/mobile/src/features/settings/appshare-network/appshareNetworkManagement.ts";

const EDGE = [
  // IPv4
  "0.0.0.0", "255.255.255.255", "256.0.0.1", "1.2.3", "1.2.3.4.5", "1.2.3.4",
  "01.2.3.4", "1.02.3.4", "1.2.3.04", "00.0.0.0", "001.1.1.1", "10.0.0.1",
  // IPv6
  "::", "::1", "1::", "1:2:3:4:5:6:7:8", "1:2:3:4:5:6:7", "1:2:3:4:5:6:7:8:9",
  "::1:2:3:4:5:6:7", "1::2:3:4:5:6:7", "1::2:3:4:5:6:7:8", "1::2::3",
  ":::", ":", ":1", "1:", "fd00::1%en0", "::ffff:192.168.0.1", "::ffff:1.2.3.4",
  "FD00:0:0:0:0:0:0:1", "fd7a:115c:a1e0::1", "12345::1", "::g", "g::1",
  // Endpoints
  "1.2.3.4:41641", "1.2.3.4:0", "1.2.3.4:65535", "1.2.3.4:65536", "1.2.3.4:",
  "1.2.3.4:00001", "010.0.0.1:41641", "fd00::20", "[fd00::20]", "[fd00::20]:41641",
  "[fd00::20]:0", "[fd00::20]:", "[fd00::20]x", "[::ffff:1.2.3.4]:41641",
  "mac.local:41641", "1:2:3:4:5:6:7:8:9", "[fd00::20]:99999",
];

const ALPHABET = "0123456789abcdefABCDEF:.[]%-";
let seed = 0x5eed;
function random(): number {
  seed = (seed * 1_103_515_245 + 12_345) & 0x7fffffff;
  return seed / 0x7fffffff;
}
function corpus(): string[] {
  const out = [...EDGE];
  for (let index = 0; index < 3000; index += 1) {
    const length = Math.floor(random() * 24);
    let value = "";
    for (let char = 0; char < length; char += 1) {
      value += ALPHABET[Math.floor(random() * ALPHABET.length)];
    }
    out.push(value);
  }
  return out;
}

const candidates = corpus();

function nativeAccepts(mode: "address" | "endpoint", values: string[]): boolean[] {
  const output = execFileSync("./r7-proof/addr-check", [mode], {
    input: `${values.join("\n")}\n`,
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
  });
  return output.trim().split("\n").map((bit) => bit === "1");
}

async function settingsAccepts(mode: "address" | "endpoint", values: string[]): Promise<boolean[]> {
  const key = mode === "address" ? "tailnetAddress" : "peerEndpoint";
  const out: boolean[] = [];
  for (const value of values) {
    const reply = JSON.stringify({
      ok: true,
      state: "running",
      peers: [],
      path: { kind: "overlay", [key]: value },
    });
    const read = await createAppShareNetworkManagement(() => ({
      call: async () => reply,
    })).readStatus();
    if (read.kind !== "status") throw new Error("expected status");
    out.push(read.status.path[key] === value);
  }
  return out;
}

let failures = 0;
for (const mode of ["address", "endpoint"] as const) {
  const native = nativeAccepts(mode, candidates);
  const settings = await settingsAccepts(mode, candidates);
  let mismatches = 0;
  candidates.forEach((value, index) => {
    if (native[index] !== settings[index]) {
      mismatches += 1;
      if (mismatches <= 10) {
        console.log(`MISMATCH ${mode} ${JSON.stringify(value)} native=${native[index]} settings=${settings[index]}`);
      }
    }
  });
  if (mismatches === 0) {
    console.log(`PASS ${mode}-grammar-parity (${candidates.length} inputs)`);
  } else {
    failures += 1;
    console.log(`FAIL ${mode}-grammar-parity ${mismatches} mismatches`);
  }
}

if (failures > 0) {
  console.log(`${failures} FAILED`);
  process.exit(1);
}
console.log("all grammar parity checks passed");
