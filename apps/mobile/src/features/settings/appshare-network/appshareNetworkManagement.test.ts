import { expect, it } from "vite-plus/test";

import { SETTINGS_PAGE_TARGETS } from "../components/settings-page-targets";
import { appShareNetworkContentPadding } from "./appshareNetworkLayout";
import {
  accountStateOf,
  createAppShareNetworkManagement,
  recoverPendingSignOut,
  signOutAvailable,
  type AppShareNetworkNative,
} from "./appshareNetworkManagement";

it("keeps a saved account across a stopped node and signs out only on matching completion evidence", async () => {
  const requests: string[] = [];
  const replies = [
    // Backgrounded or not-yet-started node: stopped, but an account is saved.
    JSON.stringify({
      ok: true,
      state: "stopped",
      peers: [],
      accountSaved: true,
      autoStartConsent: true,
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
      autoStartConsent: false,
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

  // Auto-start consent alone is not account evidence.
  const consentOnly = createAppShareNetworkManagement(() => ({
    call: async () =>
      JSON.stringify({
        ok: true,
        state: "stopped",
        peers: [],
        autoStartConsent: true,
        accountSaved: false,
        generation: 6,
      }),
  }));
  const consentOnlyRead = await consentOnly.readStatus();
  if (consentOnlyRead.kind !== "status") throw new Error("expected status");
  expect(accountStateOf(consentOnlyRead.status)).toBe("signed-out");
});

it("preserves the account on failed removal and never confirms from another generation or a bare acknowledgement", async () => {
  const replies = [
    // Android terminal failure: local removal failed, account kept.
    JSON.stringify({ ok: false, error: "logout-state", completed: true, generation: 9 }),
    JSON.stringify({
      ok: true,
      state: "error",
      peers: [],
      accountSaved: true,
      autoStartConsent: true,
      canSignOut: true,
      failure: "logout-state",
      generation: 9,
    }),
    // Held timeout: the request is still pending at generation 10.
    JSON.stringify({ ok: true, pending: true, generation: 10 }),
    JSON.stringify({ ok: true, state: "running", peers: [], generation: 10 }),
    // A completed request whose reread is an older generation is stale.
    JSON.stringify({ ok: true, completed: true, generation: 12 }),
    JSON.stringify({
      ok: true,
      state: "stopped",
      peers: [],
      failure: "signed-out",
      generation: 11,
    }),
    // Apple-style bare acknowledgement: never completion evidence.
    JSON.stringify({ ok: true }),
    JSON.stringify({ ok: true, state: "needsLogin", peers: [] }),
  ];
  const management = createAppShareNetworkManagement(() => ({
    call: async () => replies.shift() ?? JSON.stringify({ ok: false, error: "unexpected" }),
  }));

  const failed = await management.signOut();
  expect(failed.kind).toBe("failed");
  if (failed.kind !== "failed") throw new Error("expected failed");
  expect(failed.status).not.toBeNull();
  expect(failed.status && accountStateOf(failed.status)).toBe("unknown");
  // The native retry stays reachable even though the account label is unknown.
  expect(signOutAvailable(failed.status)).toBe(true);

  const held = await management.signOut();
  expect(held.kind).toBe("pending");
  if (held.kind !== "pending") throw new Error("expected pending");
  expect(held.superseded).toBe(false);

  const stale = await management.signOut();
  expect(stale.kind).toBe("pending");

  const bare = await management.signOut();
  expect(bare.kind).toBe("not-signed-out");

  // Recovery keeps the ticket unless exact evidence (or a newer generation) lands.
  const waitingStatus = {
    state: "needsLogin" as const,
    account: null,
    name: null,
    accountSaved: null,
    autoStartConsent: null,
    canSignOut: null,
    signOutFailure: null,
    generation: 10,
  };
  expect(recoverPendingSignOut(10, { kind: "status", status: waitingStatus }).kind).toBe("waiting");
  expect(
    recoverPendingSignOut(10, {
      kind: "status",
      status: { ...waitingStatus, signOutFailure: "signed-out" },
    }).kind,
  ).toBe("confirmed");
  expect(
    recoverPendingSignOut(10, { kind: "status", status: { ...waitingStatus, generation: 11 } })
      .kind,
  ).toBe("superseded");
  expect(recoverPendingSignOut(10, { kind: "unavailable" }).kind).toBe("unavailable");
});

it("settles a ticketless Apple sign-out as unconfirmed on a later healthy read and keeps its warning", async () => {
  const requests: string[] = [];
  const replies = [
    // Apple acknowledges the logout with a bare {ok}: no generation.
    JSON.stringify({ ok: true }),
    // The immediate reread fails, so nothing is attributable yet.
    JSON.stringify({ ok: false, error: "network-unavailable" }),
    // A later healthy read shows the account available again.
    JSON.stringify({ ok: true, state: "running", peers: [], generation: 7 }),
  ];
  const management = createAppShareNetworkManagement(() => ({
    call: async (request: string) => {
      requests.push(request);
      return replies.shift() ?? JSON.stringify({ ok: false, error: "unexpected" });
    },
  }));

  const outcome = await management.signOut();
  expect(outcome.kind).toBe("pending");
  if (outcome.kind !== "pending") throw new Error("expected pending");
  expect(outcome.generation).toBeNull();

  const later = await management.readStatus();
  if (later.kind !== "status") throw new Error("expected status");
  const recovery = recoverPendingSignOut(outcome.generation, later);
  expect(recovery.kind).toBe("unconfirmed");
  if (recovery.kind !== "unconfirmed") throw new Error("expected unconfirmed");
  // The fresh status still drives the normal UI, including Sign Out.
  expect(signOutAvailable(recovery.status)).toBe(true);
  // Exactly one logout was ever sent: recovery never retries it.
  expect(requests).toEqual([
    JSON.stringify({ op: "logout" }),
    JSON.stringify({ op: "status" }),
    JSON.stringify({ op: "status" }),
  ]);

  // A correlated terminal confirmation keeps its warning marker for the notice.
  const confirmed = recoverPendingSignOut(7, {
    kind: "status",
    status: {
      ...recovery.status,
      signOutFailure: "remote-revocation-unconfirmed",
    },
  });
  expect(confirmed.kind).toBe("confirmed");
  if (confirmed.kind !== "confirmed") throw new Error("expected confirmed");
  expect(confirmed.status.signOutFailure).toBe("remote-revocation-unconfirmed");
});

it("maps an unavailable reread after a logout reply straight to unavailable", async () => {
  const replies = [
    // Apple-style acknowledgement, then the module disappears.
    JSON.stringify({ ok: true }),
    JSON.stringify({ ok: false, error: "unsupported-os" }),
    // A failed logout reply whose reread is unavailable maps the same way.
    JSON.stringify({ ok: false, error: "logout-state" }),
    JSON.stringify({ ok: false, error: "unsupported-os" }),
  ];
  const management = createAppShareNetworkManagement(() => ({
    call: async () => replies.shift() ?? JSON.stringify({ ok: false, error: "unexpected" }),
  }));

  expect(await management.signOut()).toEqual({ kind: "unavailable" });
  expect(await management.signOut()).toEqual({ kind: "unavailable" });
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
