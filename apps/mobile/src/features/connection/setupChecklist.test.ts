import { expect, it } from "vite-plus/test";

import { deriveSetupChecklist, type SetupChecklistFacts } from "./setupChecklist";

const searching = { phase: "searching", names: [], unnamedCount: 0 } as const;
const readyEmpty = { phase: "ready", names: [], unnamedCount: 0 } as const;
const readyNamed = { phase: "ready", names: ["AppShare on Mac Studio"], unnamedCount: 0 } as const;
const readyUnnamed = { phase: "ready", names: [], unnamedCount: 1 } as const;
const policyDenied = { phase: "policyDenied", names: [], unnamedCount: 0 } as const;
const unavailable = { phase: "unavailable", names: [], unnamedCount: 0 } as const;
const failed = { phase: "failed", names: [], unnamedCount: 0 } as const;

const base: SetupChecklistFacts = {
  discovery: null,
  localAccess: "unknown",
  pairingAvailable: true,
  savedState: "ready",
  savedMacCount: 0,
  hasNetworkMac: false,
};

function states(facts: SetupChecklistFacts) {
  const { steps, allReady } = deriveSetupChecklist(facts);
  // The checklist is compact: at most four rows, in a stable order.
  expect(steps.map((step) => step.id)).toEqual(["macApp", "network", "permission", "savedMac"]);
  return { states: Object.fromEntries(steps.map((step) => [step.id, step.state])), allReady };
}

it("stays pending while this screen is not browsing, instead of probing", () => {
  expect(states(base)).toEqual({
    states: { macApp: "pending", network: "pending", permission: "pending", savedMac: "pending" },
    allReady: false,
  });
});

it("marks the Mac app and network done only from an observed search", () => {
  expect(states({ ...base, discovery: searching }).states).toMatchObject({
    macApp: "pending",
    network: "pending",
  });
  expect(states({ ...base, discovery: readyEmpty }).states).toMatchObject({
    macApp: "pending",
    network: "done",
  });
  for (const discovery of [readyNamed, readyUnnamed]) {
    expect(states({ ...base, discovery }).states).toMatchObject({
      macApp: "done",
      network: "done",
      permission: "done",
    });
  }
});

it("blocks nearby-only paths when discovery is unavailable on this device", () => {
  expect(states({ ...base, discovery: unavailable }).states).toMatchObject({
    macApp: "blocked",
    network: "blocked",
  });
  // A saved AppShare Network Mac still proves that path works.
  expect(states({ ...base, discovery: unavailable, hasNetworkMac: true }).states.network).toBe(
    "done",
  );
});

it("treats a failed search as retryable, never blocked", () => {
  expect(states({ ...base, discovery: failed }).states).toMatchObject({
    macApp: "pending",
    network: "pending",
  });
});

it("derives Local Network permission from existing state only", () => {
  expect(states({ ...base, discovery: policyDenied }).states.permission).toBe("blocked");
  expect(states({ ...base, localAccess: "denied" }).states.permission).toBe("blocked");
  expect(states({ ...base, localAccess: "granted" }).states.permission).toBe("done");
  expect(states(base).states.permission).toBe("pending");
});

it("marks a saved Mac done, and blocks only when pairing cannot exist", () => {
  expect(states({ ...base, savedMacCount: 1 }).states.savedMac).toBe("done");
  expect(states({ ...base, pairingAvailable: false }).states.savedMac).toBe("blocked");
  // A locked or unreadable list may still hold a pairing: pending, not blocked.
  for (const savedState of ["locked", "unreadable", null] as const) {
    expect(states({ ...base, savedState }).states.savedMac).toBe("pending");
  }
});

it("hides only when every step is done", () => {
  expect(
    states({
      ...base,
      discovery: readyNamed,
      localAccess: "granted",
      savedMacCount: 1,
    }).allReady,
  ).toBe(true);
  expect(
    states({
      ...base,
      discovery: readyNamed,
      localAccess: "granted",
      savedMacCount: 0,
    }).allReady,
  ).toBe(false);
});
