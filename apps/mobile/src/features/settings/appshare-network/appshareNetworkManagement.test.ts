import { expect, it } from "vite-plus/test";

import { SETTINGS_PAGE_TARGETS } from "../components/settings-page-targets";
import { appShareNetworkContentPadding } from "./appshareNetworkLayout";
import {
  accountStateOf,
  createAppShareNetworkManagement,
  signOutAvailable,
  type AppShareNetworkNative,
} from "./appshareNetworkManagement";

it("keeps a saved account across a stopped node and signs out only on matching completion evidence", async () => {
  const requests: string[] = [];
  const replies = [
    // Backgrounded or not-yet-started node: stopped, but the account is saved.
    JSON.stringify({
      ok: true,
      state: "stopped",
      peers: [],
      accountSaved: true,
      canSignOut: false,
      generation: 4,
    }),
    // Android completion envelope for this exact logout request.
    JSON.stringify({
      ok: true,
      completed: true,
      generation: 5,
      state: "stopped",
      failure: "signed-out",
      remoteRevoked: true,
    }),
    // Authoritative status from the same generation, after removal.
    JSON.stringify({
      ok: true,
      state: "stopped",
      peers: [],
      accountSaved: false,
      canSignOut: false,
      failure: "signed-out",
      generation: 5,
    }),
  ];
  const savedMacs: string[] = [];
  const native = {
    call: async (request: string) => {
      requests.push(request);
      return replies.shift() ?? JSON.stringify({ ok: false, error: "unexpected" });
    },
    getMacs: () => {
      savedMacs.push("getMacs");
      return "[]";
    },
    forgetPairing: () => {
      savedMacs.push("forgetPairing");
      return "{}";
    },
    resetPairings: () => {
      savedMacs.push("resetPairings");
      return "{}";
    },
  } satisfies AppShareNetworkNative & Record<string, unknown>;

  const management = createAppShareNetworkManagement(() => native);
  expect(management.isAvailable()).toBe(true);
  // The row's target must be a Settings page that the stack declares.
  expect(SETTINGS_PAGE_TARGETS).toContain("SettingsAppShareNetwork");
  // Galaxy right-rail layout: both sides keep a floor, the right inset wins.
  expect(appShareNetworkContentPadding({ top: 0, bottom: 0, left: 0, right: 0 })).toMatchObject({
    paddingLeft: 20,
    paddingRight: 20,
  });
  expect(appShareNetworkContentPadding({ top: 0, bottom: 34, left: 0, right: 48 })).toMatchObject({
    paddingBottom: 52,
    paddingRight: 48,
  });

  const read = await management.readStatus();
  if (read.kind !== "status") throw new Error("expected status");
  expect(accountStateOf(read.status)).toBe("signed-in");
  expect(signOutAvailable(read.status)).toBe(true);

  const outcome = await management.signOut();
  expect(outcome.kind).toBe("signed-out");
  if (outcome.kind !== "signed-out") throw new Error("expected signed-out");
  expect(accountStateOf(outcome.status)).toBe("signed-out");

  // Exactly the allowlisted ops: no dir, role, peer or handle from JS.
  expect(requests).toEqual([
    JSON.stringify({ op: "status" }),
    JSON.stringify({ op: "logout" }),
    JSON.stringify({ op: "status" }),
  ]);
  // Signing out never wipes the saved Mac list.
  expect(savedMacs).toEqual([]);
});

it("preserves the account on failed removal and never confirms without matching evidence", async () => {
  const replies = [
    // Android terminal failure: local removal failed, account kept.
    JSON.stringify({ ok: false, error: "logout-state", completed: true, generation: 9 }),
    JSON.stringify({
      ok: true,
      state: "error",
      peers: [],
      accountSaved: true,
      canSignOut: true,
      failure: "logout-state",
      generation: 9,
    }),
    // Apple-style bare acknowledgement, then an ambiguous stopped status.
    JSON.stringify({ ok: true }),
    JSON.stringify({ ok: true, state: "stopped", peers: [] }),
    // A completed request whose reread is an older generation is stale.
    JSON.stringify({ ok: true, completed: true, generation: 12 }),
    JSON.stringify({
      ok: true,
      state: "stopped",
      peers: [],
      failure: "signed-out",
      generation: 11,
    }),
    // A completed request with no readable authoritative answer.
    JSON.stringify({ ok: true, completed: true, generation: 13 }),
    "not-json",
  ];
  const management = createAppShareNetworkManagement(() => ({
    call: async () =>
      replies.shift() ?? JSON.stringify({ ok: false, error: "unexpected" }),
  }));

  const failed = await management.signOut();
  expect(failed.kind).toBe("failed");
  if (failed.kind !== "failed") throw new Error("expected failed");
  expect(failed.status).not.toBeNull();
  expect(failed.status && accountStateOf(failed.status)).toBe("unknown");
  // The native retry stays reachable even though the account label is unknown.
  expect(signOutAvailable(failed.status)).toBe(true);

  // Neither a bare acknowledgement nor an old generation may become success.
  expect((await management.signOut()).kind).toBe("pending");
  expect((await management.signOut()).kind).toBe("pending");
  expect((await management.signOut()).kind).toBe("pending");
});

it("treats a missing or unsupported native API as unavailable", async () => {
  const absent = createAppShareNetworkManagement(() => undefined);
  expect(absent.isAvailable()).toBe(false);
  expect(await absent.readStatus()).toEqual({ kind: "unavailable" });
  expect(await absent.signOut()).toEqual({ kind: "unavailable" });

  const unsupported = createAppShareNetworkManagement(() => ({
    call: async () => JSON.stringify({ ok: false, error: "unsupported-os" }),
  }));
  expect(await unsupported.readStatus()).toEqual({ kind: "unavailable" });
  expect(await unsupported.signOut()).toEqual({ kind: "unavailable" });
});
