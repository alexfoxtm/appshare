// Cross-language proof: the exact path JSON the iOS HomePathStatus projection
// emits is fed through the real Settings parser and presentation, and every
// route fact Swift emitted must survive to the displayed fields.
//
// Run from this worktree after building r7-proof/emit-path:
//   node r7-proof/js-proof.mts
//
// The emitter drives the real Swift projection with synthetic offline engine
// replies. Nothing here touches a device, a service or the network.

import { execFileSync } from "node:child_process";

import {
  createAppShareNetworkManagement,
  presentAppSharePath,
  type AppShareAccountStatus,
} from "../apps/mobile/src/features/settings/appshare-network/appshareNetworkManagement.ts";

interface Emitted {
  readonly case: string;
  readonly path: Record<string, unknown> | null;
}

const lines = execFileSync("./r7-proof/emit-path", { encoding: "utf8" })
  .trim()
  .split("\n")
  .map((line) => JSON.parse(line) as Emitted);

const ROUTE_KEYS = ["via", "region", "peerEndpoint", "tailnetAddress"] as const;
const SAMPLE_KEYS = ["rttMs", "sampleAgeMs", "transport"] as const;

let failures = 0;
function check(name: string, condition: boolean, detail = ""): void {
  if (condition) {
    console.log(`PASS ${name}`);
  } else {
    failures += 1;
    console.log(`FAIL ${name} ${detail}`);
  }
}

async function parse(path: Record<string, unknown> | null): Promise<AppShareAccountStatus> {
  // Exactly the bridge envelope: projectStatus nests the path under a status
  // reply and EngineBoundary serializes it with JSONSerialization.
  const reply = JSON.stringify({ ok: true, state: "running", peers: [], path });
  const read = await createAppShareNetworkManagement(() => ({
    call: async () => reply,
  })).readStatus();
  if (read.kind !== "status") throw new Error("expected status");
  return read.status;
}

for (const { case: name, path } of lines) {
  const status = await parse(path);
  const shown = presentAppSharePath(status.path);
  const emittedRoute = ROUTE_KEYS.filter((key) => path?.[key] !== undefined);
  const emittedSample = SAMPLE_KEYS.filter((key) => path?.[key] !== undefined);

  // Every emitted route fact must be the same value after parsing and after
  // presentation. A value the parser drops is a demonstrated format loss.
  for (const key of emittedRoute) {
    const raw = path?.[key];
    const parsed = status.path[key];
    const displayed = shown[key as "via" | "region" | "peerEndpoint" | "tailnetAddress"];
    check(`${name}:${key}`, parsed === raw && displayed === raw,
      `emitted ${JSON.stringify(raw)} parsed ${JSON.stringify(parsed)} displayed ${JSON.stringify(displayed)}`);
  }
  for (const key of emittedSample) {
    const raw = path?.[key];
    const parsed = status.path[key as "rttMs" | "sampleAgeMs" | "transport"];
    check(`${name}:${key}`, parsed === raw, `emitted ${JSON.stringify(raw)} parsed ${JSON.stringify(parsed)}`);
  }

  // A stale read must contribute no route facts on either side.
  if (name === "stale-reply") {
    check(`${name}:no-route`,
      status.path.via === "unknown" && status.path.region === null &&
        status.path.peerEndpoint === null && status.path.tailnetAddress === null &&
        shown.via === "unknown" && shown.region === null &&
        shown.peerEndpoint === null && shown.tailnetAddress === null);
  }

  // The displayed fields the Settings rows read, for the record.
  console.log(`  ${name}: emitted [${[...emittedRoute, ...emittedSample].join(", ")}] ` +
    `displayed via=${shown.via} region=${shown.region ?? "null"} ` +
    `endpoint=${shown.peerEndpoint ?? "null"} tailnet=${shown.tailnetAddress ?? "null"}`);
}

if (failures > 0) {
  console.log(`${failures} FAILED`);
  process.exit(1);
}
console.log("all cross-language path checks passed");
