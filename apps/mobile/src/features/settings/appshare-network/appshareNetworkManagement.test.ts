import { expect, it } from "vite-plus/test";

import { SETTINGS_PAGE_TARGETS } from "../components/settings-page-targets";
import { appShareNetworkContentPadding } from "./appshareNetworkLayout";
import {
  accountStateOf,
  APP_SHARE_SAMPLE_FRESH_MS,
  APP_SHARE_STATUS_EVENT,
  createAppShareNetworkManagement,
  formatAppShareAccountIdentity,
  presentAppShareAccount,
  presentAppSharePath,
  recoverPendingSignOut,
  signOutAvailable,
  type AppShareNetworkNative,
} from "./appshareNetworkManagement";

it("keeps a saved account across Stop and credits its exact logout reply after a later Start", async () => {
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
    // A later operation has already published a current account.
    JSON.stringify({
      ok: true,
      state: "running",
      peers: [],
      accountSaved: true,
      autoStartConsent: true,
      canSignOut: true,
      generation: 6,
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
  // The floating navigation adds its own clearance on top of the safe area.
  expect(
    appShareNetworkContentPadding({ top: 0, bottom: 34, left: 0, right: 48 }, 82),
  ).toMatchObject({ paddingBottom: 52 + 82 });

  const read = await management.readStatus();
  if (read.kind !== "status") throw new Error("expected status");
  expect(accountStateOf(read.status)).toBe("signed-in");
  expect(signOutAvailable(read.status)).toBe(true);

  const outcome = await management.signOut();
  expect(outcome.kind).toBe("signed-out");
  if (outcome.kind !== "signed-out") throw new Error("expected signed-out");
  expect(accountStateOf(outcome.status)).toBe("signed-in");
  expect(outcome.removal).toEqual({ marker: "signed-out", remoteRevoked: true });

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
  expect(held.generation).toBe(10);

  const stale = await management.signOut();
  expect(stale.kind).toBe("pending");

  const bare = await management.signOut();
  expect(bare.kind).toBe("not-signed-out");

  // Recovery keeps the ticket unless exact evidence (or a newer generation) lands.
  const waitingStatus = {
    state: "needsLogin" as const,
    account: null,
    name: null,
    tailnet: null,
    displayName: null,
    selfID: null,
    accountSaved: null,
    autoStartConsent: null,
    canSignOut: null,
    signOutFailure: null,
    generation: 10,
    lastLogout: undefined,
    path: {
      kind: "unknown" as const,
      interface: "unknown" as const,
      localAddress: null,
      peerAddress: null,
      via: "unknown" as const,
      region: null,
      peerEndpoint: null,
      tailnetAddress: null,
      stale: false,
      rttMs: null,
      sampleAgeMs: null,
      transport: "unknown" as const,
    },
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
  expect(confirmed.removal.marker).toBe("remote-revocation-unconfirmed");
});

it("confirms or fails a held Android logout from its exact result across lifecycle changes", async () => {
  const requests: string[] = [];
  const replies = [
    { ok: true, pending: true, generation: 10 },
    {
      ok: true,
      state: "running",
      generation: 11,
      lastLogout: { ok: true, pending: true, generation: 10 },
    },
    {
      ok: true,
      state: "stopped",
      generation: 0,
      accountSaved: false,
      lastLogout: {
        ok: true,
        completed: true,
        generation: 10,
        state: "stopped",
        failure: "logout-preference",
        remoteRevoked: false,
      },
    },
    {
      ok: true,
      state: "running",
      generation: 11,
      lastLogout: { ok: false, completed: true, generation: 10, error: "logout-state" },
    },
  ];
  const management = createAppShareNetworkManagement(() => ({
    call: async (request: string) => {
      requests.push(request);
      return JSON.stringify(replies.shift());
    },
  }));

  const result = await management.signOut();
  if (result.kind !== "pending") throw new Error("expected pending");
  expect(result.generation).toBe(10);
  expect(result.status && accountStateOf(result.status)).toBe("signed-in");
  expect(recoverPendingSignOut(result.generation, await management.readStatus())).toMatchObject({
    kind: "confirmed",
    status: { generation: 0, accountSaved: false },
    removal: { marker: "logout-preference", remoteRevoked: false },
  });
  expect(recoverPendingSignOut(result.generation, await management.readStatus()).kind).toBe(
    "failed",
  );
  expect(requests.map((request) => JSON.parse(request))).toEqual([
    { op: "logout" },
    { op: "status" },
    { op: "status" },
    { op: "status" },
  ]);
});

it("refuses stale or malformed Android logout evidence and spends tickets on a newer logout", async () => {
  const removed = {
    ok: true,
    completed: true,
    generation: 10,
    state: "stopped",
    failure: "signed-out",
    remoteRevoked: true,
  };
  const cases = [
    [{ ...removed, generation: 9 }, "waiting"],
    [null, "waiting"],
    [{ ...removed, generation: "10" }, "waiting"],
    [{ ...removed, generation: Number.MAX_SAFE_INTEGER + 1 }, "waiting"],
    [{ ...removed, pending: true }, "waiting"],
    [{ ...removed, failure: "needs-login" }, "waiting"],
    [{ ...removed, remoteRevoked: "true" }, "waiting"],
    [{ ...removed, remoteRevoked: false }, "waiting"],
    [{ ok: true, pending: true, generation: 11 }, "superseded"],
  ] as const;
  for (const [lastLogout, expected] of cases) {
    const management = createAppShareNetworkManagement(() => ({
      call: async () =>
        JSON.stringify({
          ok: true,
          state: "stopped",
          generation: 10,
          failure: "signed-out",
          lastLogout,
        }),
    }));
    expect(recoverPendingSignOut(10, await management.readStatus()).kind).toBe(expected);
  }
});

it("maps an unavailable reread after a logout reply straight to unavailable", async () => {
  const replies = [
    // Apple-style acknowledgement, then the module disappears.
    JSON.stringify({ ok: true }),
    JSON.stringify({ ok: false, error: "unsupported-os" }),
    // A failed logout reply whose reread is unavailable maps the same way.
    JSON.stringify({ ok: false, error: "logout-state" }),
    JSON.stringify({ ok: false, error: "unsupported-os" }),
    // Even a terminal Android reply cannot claim success after availability is lost.
    JSON.stringify({
      ok: true,
      completed: true,
      generation: 10,
      state: "stopped",
      failure: "signed-out",
      remoteRevoked: true,
    }),
    JSON.stringify({ ok: false, error: "unsupported-os" }),
  ];
  const management = createAppShareNetworkManagement(() => ({
    call: async () => replies.shift() ?? JSON.stringify({ ok: false, error: "unexpected" }),
  }));

  expect(await management.signOut()).toEqual({ kind: "unavailable" });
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

it("binds sign-in to one opaque native request and never projects a login URL", async () => {
  const requests: string[] = [];
  const signInRequests: string[] = [];
  const native = {
    call: async (request: string) => {
      requests.push(request);
      // Even a status that still carries the engine's URL must not reach JS.
      return JSON.stringify({
        ok: true,
        state: "needsLogin",
        peers: [],
        authURL: "https://login.tailscale.com/a/secret",
      });
    },
    signIn: async (requestId: string) => {
      signInRequests.push(requestId);
      return JSON.stringify({ ok: true, phase: "opened" });
    },
    cancelSignIn: () => {},
  } satisfies AppShareNetworkNative;
  const management = createAppShareNetworkManagement(() => native);

  const read = await management.readStatus();
  if (read.kind !== "status") throw new Error("expected status");
  expect(JSON.stringify(read.status)).not.toContain("login.tailscale.com");
  expect(read.status).not.toHaveProperty("authURL");

  const attempt = management.beginSignIn?.();
  if (!attempt) throw new Error("expected sign-in");
  expect(attempt.requestId).toMatch(/^signin-[a-z0-9]+-[a-z0-9]+$/);
  expect(await attempt.result).toEqual({ kind: "opened" });
  expect(signInRequests).toEqual([attempt.requestId]);
  // The only engine request in this flow is the status read: start and login
  // belong to the native sign-in driver, not to JavaScript.
  expect(requests).toEqual([JSON.stringify({ op: "status" })]);
  const stop = createAppShareNetworkManagement(() => ({
    call: async (operation) =>
      operation === JSON.stringify({ op: "stop" })
        ? JSON.stringify({ ok: true })
        : JSON.stringify({ ok: true, state: "stopped" }),
  }));
  expect(await stop.stop?.()).toMatchObject({ kind: "stopped", status: { state: "stopped" } });
});

it("discards a delayed native sign-in reply after cancellation and rejects a URL field", async () => {
  const cancelled: string[] = [];
  let deliver!: (raw: string) => void;
  const native = {
    signIn: () =>
      new Promise<string>((resolve) => {
        deliver = resolve;
      }),
    cancelSignIn: (requestId: string) => {
      cancelled.push(requestId);
    },
  } satisfies AppShareNetworkNative;
  const management = createAppShareNetworkManagement(() => native);

  const attempt = management.beginSignIn?.();
  if (!attempt) throw new Error("expected sign-in");
  attempt.cancel();
  expect(cancelled).toEqual([attempt.requestId]);
  // The native handoff lands after Cancel, carrying the login URL it must not
  // leak. The cancelled owner settles cancelled.
  deliver(
    JSON.stringify({
      ok: true,
      phase: "opened",
      authURL: "https://login.tailscale.com/a/secret",
    }),
  );
  const late = await attempt.result;
  expect(late).toEqual({ kind: "cancelled" });
  expect(JSON.stringify(late)).not.toContain("tailscale");

  // Even without cancellation, a reply that carries any extra field (a URL)
  // is refused whole instead of projecting it.
  const strict = createAppShareNetworkManagement(() => ({
    signIn: async () =>
      JSON.stringify({
        ok: true,
        phase: "opened",
        authURL: "https://login.tailscale.com/a/secret",
      }),
    cancelSignIn: () => {},
  }));
  const second = strict.beginSignIn?.();
  if (!second) throw new Error("expected sign-in");
  const rejected = await second.result;
  expect(rejected).toEqual({ kind: "failed", code: "invalid-reply" });
  expect(JSON.stringify(rejected)).not.toContain("tailscale");
  const partial = createAppShareNetworkManagement(() => ({
    signIn: native.signIn,
    call: async () => JSON.stringify({ ok: true, state: "running" }),
  }));
  expect(partial.beginSignIn).toBeUndefined();
  expect(await partial.stop?.()).toMatchObject({ kind: "failed", code: "stop-unconfirmed" });
});

it("projects only observed path facts and keeps addresses for the local path alone", async () => {
  const managementFor = (path: unknown) =>
    createAppShareNetworkManagement(() => ({
      call: async () => JSON.stringify({ ok: true, state: "running", peers: [], path }),
    }));

  const local = await managementFor({
    kind: "local",
    interface: "wifi",
    localAddress: "192.168.1.5",
    peerAddress: "192.168.1.20",
    stale: false,
    rttMs: 24,
    sampleAgeMs: 800,
    transport: "tcp",
  }).readStatus();
  if (local.kind !== "status") throw new Error("expected status");
  expect(local.status.path).toEqual({
    kind: "local",
    interface: "wifi",
    localAddress: "192.168.1.5",
    peerAddress: "192.168.1.20",
    via: "unknown",
    region: null,
    peerEndpoint: null,
    tailnetAddress: null,
    stale: false,
    rttMs: 24,
    sampleAgeMs: 800,
    transport: "tcp",
  });

  // The overlay path is managed by AppShare Network: no address is carried,
  // even if a future native reply tried to attach one. The app's overlay
  // socket is loopback to the engine, so an attached sample and its transport
  // can never describe the Mac round trip and are dropped too.
  const overlay = await managementFor({
    kind: "overlay",
    interface: "cellular",
    localAddress: "192.168.1.5",
    peerAddress: "100.64.0.9",
    rttMs: 31,
    sampleAgeMs: 5000,
    transport: "udp",
  }).readStatus();
  if (overlay.kind !== "status") throw new Error("expected status");
  expect(overlay.status.path).toEqual({
    kind: "overlay",
    interface: "cellular",
    localAddress: null,
    peerAddress: null,
    via: "unknown",
    region: null,
    peerEndpoint: null,
    tailnetAddress: null,
    stale: false,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
  });

  // Unknown kinds, non-numeric "addresses" (a token or host name), malformed
  // metrics and an unnamed transport never reach the UI as facts.
  for (const path of [
    {
      kind: "local",
      interface: "wifi",
      localAddress: "token-abc",
      peerAddress: "mac.local",
      rttMs: -1,
      sampleAgeMs: "800",
      transport: "TCP",
    },
    { kind: "local", interface: "wifi", localAddress: "10.0.0.1:7455", rttMs: 1e9 },
    { kind: "relay", interface: "wifi", localAddress: "10.0.0.1", transport: "quic" },
    { kind: "local", interface: "wifi", localAddress: "999.0.0.1" },
    "not-a-record",
    null,
  ]) {
    const read = await managementFor(path).readStatus();
    if (read.kind !== "status") throw new Error("expected status");
    expect(["local", "unknown"]).toContain(read.status.path.kind);
    expect(read.status.path.localAddress).toBeNull();
    expect(read.status.path.peerAddress).toBeNull();
    expect(read.status.path.via).toBe("unknown");
    expect(read.status.path.region).toBeNull();
    expect(read.status.path.peerEndpoint).toBeNull();
    expect(read.status.path.tailnetAddress).toBeNull();
    expect(read.status.path.rttMs).toBeNull();
    expect(read.status.path.sampleAgeMs).toBeNull();
    expect(read.status.path.transport).toBe("unknown");
  }

  // A round trip and its age are one sample: a half is never shown.
  const halfSample = await managementFor({
    kind: "local",
    interface: "wifi",
    rttMs: 24,
    transport: "tcp",
  }).readStatus();
  if (halfSample.kind !== "status") throw new Error("expected status");
  expect(halfSample.status.path.rttMs).toBeNull();
  expect(halfSample.status.path.sampleAgeMs).toBeNull();
  expect(halfSample.status.path.transport).toBe("unknown");

  // A named transport survives only with a complete sample; no name is
  // bounded to Unknown instead of a guessed TCP or UDP.
  const noTransport = await managementFor({
    kind: "local",
    interface: "wifi",
    rttMs: 24,
    sampleAgeMs: 800,
  }).readStatus();
  if (noTransport.kind !== "status") throw new Error("expected status");
  expect(noTransport.status.path.rttMs).toBe(24);
  expect(noTransport.status.path.sampleAgeMs).toBe(800);
  expect(noTransport.status.path.transport).toBe("unknown");

  // A record from a retired attempt projects whole to unknown: its kind,
  // interface, addresses and measured sample never reach Settings as if
  // they described the current path.
  const stale = await managementFor({
    kind: "local",
    interface: "ethernet",
    localAddress: "fd00::5",
    peerAddress: "fd00::20",
    stale: true,
    rttMs: 24,
    sampleAgeMs: 800,
    transport: "tcp",
  }).readStatus();
  if (stale.kind !== "status") throw new Error("expected status");
  expect(stale.status.path).toEqual({
    kind: "unknown",
    interface: "unknown",
    localAddress: null,
    peerAddress: null,
    via: "unknown",
    region: null,
    peerEndpoint: null,
    tailnetAddress: null,
    stale: true,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
  });

  // An unrecognized interface name degrades to unknown, never a made-up fact.
  const oddInterface = await managementFor({
    kind: "local",
    interface: "token-abc",
    localAddress: "10.0.0.5",
    peerAddress: "10.0.0.20",
    stale: false,
  }).readStatus();
  if (oddInterface.kind !== "status") throw new Error("expected status");
  expect(oddInterface.status.path).toEqual({
    kind: "local",
    interface: "unknown",
    localAddress: "10.0.0.5",
    peerAddress: "10.0.0.20",
    via: "unknown",
    region: null,
    peerEndpoint: null,
    tailnetAddress: null,
    stale: false,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
  });

  // Only the literal boolean true marks a record stale; a string is not evidence.
  const nonBooleanStale = await managementFor({
    kind: "local",
    interface: "wifi",
    localAddress: "10.0.0.5",
    peerAddress: "10.0.0.20",
    stale: "true",
  }).readStatus();
  if (nonBooleanStale.kind !== "status") throw new Error("expected status");
  expect(nonBooleanStale.status.path.stale).toBe(false);
  expect(nonBooleanStale.status.path.localAddress).toBe("10.0.0.5");
  expect(nonBooleanStale.status.path.peerAddress).toBe("10.0.0.20");

  // A reply without any path projection is explicitly unknown.
  const absentPath = await managementFor(undefined).readStatus();
  if (absentPath.kind !== "status") throw new Error("expected status");
  expect(absentPath.status.path).toEqual({
    kind: "unknown",
    interface: "unknown",
    localAddress: null,
    peerAddress: null,
    via: "unknown",
    region: null,
    peerEndpoint: null,
    tailnetAddress: null,
    stale: false,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
  });

  // Presentation omits absent facts instead of naming them. A zero RTT is a
  // real measurement, not a missing one.
  expect(presentAppSharePath(absentPath.status.path)).toMatchObject({
    unconfirmed: false,
    kind: "unknown",
    via: "unknown",
    region: null,
    interface: null,
    localAddress: null,
    peerAddress: null,
    tailnetAddress: null,
    peerEndpoint: null,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
    hasDetails: false,
  });
  const zero = presentAppSharePath({
    ...absentPath.status.path,
    kind: "local",
    interface: "wifi",
    localAddress: "192.0.2.5",
    peerAddress: "192.0.2.20",
    rttMs: 0,
    sampleAgeMs: 10,
    transport: "tcp",
  });
  expect(zero.rttMs).toBe(0);
  expect(zero.hasDetails).toBe(true);

  // Stale, expired and half-sample records drop every observation-derived
  // value; the strict freshness boundary keeps an exactly-fresh sample.
  expect(presentAppSharePath(stale.status.path)).toMatchObject({
    unconfirmed: true,
    kind: "unknown",
    via: "unknown",
    region: null,
    interface: null,
    localAddress: null,
    peerAddress: null,
    tailnetAddress: null,
    peerEndpoint: null,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
    hasDetails: false,
  });
  expect(presentAppSharePath(absentPath.status.path, true).hasDetails).toBe(false);
  expect(
    presentAppSharePath({ ...absentPath.status.path, rttMs: 24, sampleAgeMs: null }).rttMs,
  ).toBeNull();
  expect(
    presentAppSharePath({
      ...absentPath.status.path,
      sampleAgeMs: APP_SHARE_SAMPLE_FRESH_MS,
    }).unconfirmed,
  ).toBe(false);
  expect(
    presentAppSharePath({
      ...absentPath.status.path,
      sampleAgeMs: APP_SHARE_SAMPLE_FRESH_MS + 1,
    }).unconfirmed,
  ).toBe(true);
});

it("accepts exactly the well-formed IPv6 literals", async () => {
  const localAddressOf = async (localAddress: string) => {
    const read = await createAppShareNetworkManagement(() => ({
      call: async () =>
        JSON.stringify({
          ok: true,
          state: "running",
          peers: [],
          path: { kind: "local", localAddress },
        }),
    })).readStatus();
    if (read.kind !== "status") throw new Error("expected status");
    return read.status.path.localAddress;
  };

  // Compressed leading, trailing and middle forms, a full address and the
  // uppercase hex spelling all round-trip untouched.
  const accepted = [
    "::",
    "::1",
    "::1:2:3:4:5:6:7",
    "1::",
    "1:2:3:4:5:6:7::",
    "1::8",
    "1:2:3:4:5:6::8",
    "1:2:3:4:5::6:7",
    "fd00::20",
    "1:2:3:4:5:6:7:8",
    "FD00:0:0:0:0:0:0:1",
  ];
  for (const address of accepted) {
    expect(await localAddressOf(address)).toBe(address);
  }

  // Wrong group counts, a lone boundary colon, a second compression, oversized
  // groups, zones, the embedded-IPv4 shorthand and leading-zero IPv4 are all
  // refused.
  const refused = [
    "1:2:3:4:5:6:7",
    "1:2:3:4:5:6:7:8:9",
    "1:2:3:4:5:6:7:8::",
    "::1:2:3:4:5:6:7:8",
    "1::2:3:4:5:6:7:8",
    ":1:2:3:4:5:6:7",
    "1:2:3:4:5:6:7:",
    ":",
    ":::",
    "1:::2",
    "1::2::3",
    "12345::1",
    "fd00::1%en0",
    "::ffff:192.168.0.1",
    "010.0.0.1",
    "::g",
    "",
  ];
  for (const address of refused) {
    expect(await localAddressOf(address)).toBeNull();
  }
});

it("accepts the reported route facts and refuses anything that is not an exact token", async () => {
  const managementFor = (path: unknown) =>
    createAppShareNetworkManagement(() => ({
      call: async () => JSON.stringify({ ok: true, state: "running", peers: [], path }),
    }));

  const relay = await managementFor({
    kind: "overlay",
    interface: "cellular",
    stale: false,
    via: "derp",
    region: "fra",
    peerEndpoint: "192.0.2.20:41641",
    tailnetAddress: "100.64.0.9",
  }).readStatus();
  if (relay.kind !== "status") throw new Error("expected status");
  expect(relay.status.path).toMatchObject({
    via: "derp",
    region: "fra",
    peerEndpoint: "192.0.2.20:41641",
    tailnetAddress: "100.64.0.9",
  });

  const direct = await managementFor({
    kind: "local",
    interface: "wifi",
    stale: false,
    via: "direct",
    region: null,
    peerEndpoint: "[fd00::20]:41641",
    tailnetAddress: "fd00::5",
  }).readStatus();
  if (direct.kind !== "status") throw new Error("expected status");
  expect(direct.status.path).toMatchObject({
    via: "direct",
    region: null,
    peerEndpoint: "[fd00::20]:41641",
    tailnetAddress: "fd00::5",
  });

  // A bare IPv6 endpoint without a port is a numeric literal, not guesswork.
  const bareIpv6 = await managementFor({
    kind: "overlay",
    interface: "wifi",
    stale: false,
    peerEndpoint: "fd00::20",
  }).readStatus();
  if (bareIpv6.kind !== "status") throw new Error("expected status");
  expect(bareIpv6.status.path.peerEndpoint).toBe("fd00::20");

  // Anything outside the exact tokens is refused: a future route name, a
  // display-case region, a host name endpoint, a CIDR tailnet address and
  // out-of-range ports never reach the UI as facts. No route is inferred.
  const refused: Array<{
    readonly path: Record<string, unknown>;
    readonly via: "unknown" | "direct" | "derp";
    readonly region: string | null;
    readonly peerEndpoint: string | null;
    readonly tailnetAddress: string | null;
  }> = [
    {
      path: {
        via: "relay",
        region: "fra",
        peerEndpoint: "192.0.2.20:41641",
        tailnetAddress: "100.64.0.9",
      },
      via: "unknown",
      region: "fra",
      peerEndpoint: "192.0.2.20:41641",
      tailnetAddress: "100.64.0.9",
    },
    {
      path: {
        via: "DIRECT",
        region: "FRA",
        peerEndpoint: "mac.local:41641",
        tailnetAddress: "100.64.0.9/32",
      },
      via: "unknown",
      region: null,
      peerEndpoint: null,
      tailnetAddress: null,
    },
    {
      path: {
        via: "derp",
        region: "Frankfurt!",
        peerEndpoint: "192.0.2.20:0",
        tailnetAddress: "vpn",
      },
      via: "derp",
      region: null,
      peerEndpoint: null,
      tailnetAddress: null,
    },
    {
      path: {
        via: "direct",
        region: "",
        peerEndpoint: "192.0.2.20:",
        tailnetAddress: "999.0.0.1",
      },
      via: "direct",
      region: null,
      peerEndpoint: null,
      tailnetAddress: null,
    },
    {
      // Valid to inet_pton, refused here: the native projection must not
      // emit a spelling this parser drops.
      path: {
        via: "direct",
        peerEndpoint: "010.0.0.1:41641",
        tailnetAddress: "::ffff:100.64.0.9",
      },
      via: "direct",
      region: null,
      peerEndpoint: null,
      tailnetAddress: null,
    },
    {
      path: {
        via: "derp",
        region: "fra",
        peerEndpoint: "192.0.2.20:99999",
        tailnetAddress: "100.64.0.9",
      },
      via: "derp",
      region: "fra",
      peerEndpoint: null,
      tailnetAddress: "100.64.0.9",
    },
    {
      path: { via: null, region: null, peerEndpoint: null, tailnetAddress: null },
      via: "unknown",
      region: null,
      peerEndpoint: null,
      tailnetAddress: null,
    },
  ];
  for (const { path, ...expected } of refused) {
    const read = await managementFor({
      kind: "overlay",
      interface: "cellular",
      stale: false,
      ...path,
    }).readStatus();
    if (read.kind !== "status") throw new Error("expected status");
    expect(read.status.path).toMatchObject(expected);
  }

  // A stale record drops the new route facts with everything else.
  const staleRelay = await managementFor({
    kind: "overlay",
    interface: "cellular",
    stale: true,
    via: "derp",
    region: "fra",
    peerEndpoint: "192.0.2.20:41641",
    tailnetAddress: "100.64.0.9",
  }).readStatus();
  if (staleRelay.kind !== "status") throw new Error("expected status");
  expect(staleRelay.status.path.via).toBe("unknown");
  expect(staleRelay.status.path.region).toBeNull();
  expect(staleRelay.status.path.peerEndpoint).toBeNull();
  expect(staleRelay.status.path.tailnetAddress).toBeNull();
});

it("derives the account identity from the native identity fields alone", async () => {
  const managementFor = (status: Record<string, unknown>) =>
    createAppShareNetworkManagement(() => ({
      call: async () => JSON.stringify({ ok: true, peers: [], ...status }),
    }));

  // All fields reported: the login, the tailnet and the display name.
  const full = await managementFor({
    state: "running",
    account: "ada@example.com",
    name: "iPad",
    tailnet: "example.ts.net",
    displayName: "Ada iPad",
    selfID: "node-abc123",
  }).readStatus();
  if (full.kind !== "status") throw new Error("expected status");
  expect(full.status.account).toBe("ada@example.com");
  expect(full.status.tailnet).toBe("example.ts.net");
  expect(full.status.displayName).toBe("Ada iPad");
  expect(full.status.selfID).toBe("node-abc123");
  expect(formatAppShareAccountIdentity(full.status)).toEqual({
    login: "ada@example.com",
    tailnet: "example.ts.net",
    device: "Ada iPad",
  });

  // A login URL is never an identity label, even if the engine ever echoed one.
  const urlLeak = await managementFor({
    state: "running",
    account: "https://login.tailscale.com/a/secret",
    tailnet: "https://example.ts.net/a/login",
    displayName: "Ada iPad",
    selfID: "node-abc123",
  }).readStatus();
  if (urlLeak.kind !== "status") throw new Error("expected status");
  expect(urlLeak.status.account).toBeNull();
  expect(urlLeak.status.tailnet).toBeNull();
  expect(urlLeak.status.displayName).toBe("Ada iPad");

  // A malformed node id is refused; overlong labels are refused.
  const malformed = await managementFor({
    state: "running",
    account: "ada@example.com",
    name: "iPad",
    tailnet: "x".repeat(129),
    displayName: "  ",
    selfID: "node/abc:123",
  }).readStatus();
  if (malformed.kind !== "status") throw new Error("expected status");
  expect(malformed.status.tailnet).toBeNull();
  expect(malformed.status.displayName).toBeNull();
  expect(malformed.status.selfID).toBeNull();
});

it("formats one deterministic identity regardless of the reported underlay", () => {
  const identity = {
    account: "ada@example.com",
    tailnet: "example.ts.net",
    displayName: "Ada iPad",
    name: "iPad",
    selfID: "node-abc123",
  };
  // All fields: the login, the tailnet and the display name win.
  expect(formatAppShareAccountIdentity(identity)).toEqual({
    login: "ada@example.com",
    tailnet: "example.ts.net",
    device: "Ada iPad",
  });

  // Missing email: the tailnet still identifies the login context; the
  // login reads as not reported instead of alternating to a generic line.
  expect(formatAppShareAccountIdentity({ ...identity, account: null })).toEqual({
    login: null,
    tailnet: "example.ts.net",
    device: "Ada iPad",
  });

  // Missing tailnet: the login still stands on its own.
  expect(formatAppShareAccountIdentity({ ...identity, tailnet: null })).toEqual({
    login: "ada@example.com",
    tailnet: null,
    device: "Ada iPad",
  });

  // The device prefers the display name, then the bare name.
  expect(formatAppShareAccountIdentity({ ...identity, displayName: null }).device).toBe("iPad");

  // Node-id-only fallback: the node id names the device inside the
  // structured triple, never as the whole account row on its own.
  expect(
    formatAppShareAccountIdentity({
      account: null,
      tailnet: null,
      displayName: null,
      name: null,
      selfID: "node-abc123",
    }),
  ).toEqual({ login: null, tailnet: null, device: "node-abc123" });

  // Nothing reported: every fact reads as not reported.
  expect(
    formatAppShareAccountIdentity({
      account: null,
      tailnet: null,
      displayName: null,
      name: null,
      selfID: null,
    }),
  ).toEqual({ login: null, tailnet: null, device: null });

  // Presentation drops placeholders and a repeated part, spells a generic
  // host token, prefers a real display label and never shows a node id.
  expect(
    presentAppShareAccount({
      account: "Unknown",
      tailnet: "  ",
      displayName: null,
      name: "iphone",
      selfID: "node-abc123",
    }),
  ).toEqual({ login: null, tailnet: null, device: "iPhone" });
  expect(
    presentAppShareAccount({
      account: "ada@example.com",
      tailnet: "ada@example.com",
      displayName: "Studio Phone",
      name: "iphone",
      selfID: "node-abc123",
    }),
  ).toEqual({ login: "ada@example.com", tailnet: null, device: "Studio Phone" });
  expect(
    presentAppShareAccount({
      account: null,
      tailnet: null,
      displayName: null,
      name: null,
      selfID: "node-abc123",
    }).device,
  ).toBeNull();

  // The engine's generated hostname ends in the installation's 16-hex
  // identifier. It is never a device display name, and it never masks the
  // safe generic label reported beside it.
  expect(
    presentAppShareAccount({
      account: "Unknown",
      tailnet: "example.ts.net",
      displayName: "iphone",
      name: "appshare-ipad-iphone-0123456789abcdef",
      selfID: "node-abc123",
    }),
  ).toEqual({ login: null, tailnet: "example.ts.net", device: "iPhone" });
  expect(
    presentAppShareAccount({
      account: null,
      tailnet: null,
      displayName: null,
      name: "appshare-ipad-iphone-0123456789abcdef",
      selfID: "node-abc123",
    }).device,
  ).toBeNull();
  // A literal display label still outranks the generic token.
  expect(
    presentAppShareAccount({
      account: null,
      tailnet: null,
      displayName: "Studio Phone",
      name: "appshare-ipad-iphone-0123456789abcdef",
      selfID: "node-abc123",
    }).device,
  ).toBe("Studio Phone");
});

it("keeps a tailnet-only account signed in across a handover that drops the email", async () => {
  const management = createAppShareNetworkManagement(() => ({
    call: async () =>
      JSON.stringify({
        ok: true,
        state: "needsLogin",
        peers: [],
        account: null,
        tailnet: "example.ts.net",
        generation: 9,
      }),
  }));
  const read = await management.readStatus();
  if (read.kind !== "status") throw new Error("expected status");
  expect(accountStateOf(read.status)).toBe("signed-in");
  expect(signOutAvailable(read.status)).toBe(true);
});

it("subscribes to native status refreshes and degrades to focus-driven reads", () => {
  const seen: string[] = [];
  const removed: string[] = [];
  const withEvents = createAppShareNetworkManagement(() => ({
    addListener: (event: string, _listener: () => void) => {
      seen.push(event);
      return { remove: () => void removed.push(event) };
    },
  }));
  expect(withEvents.subscribeStatus).toBeDefined();
  const listener = () => {};
  const unsubscribe = withEvents.subscribeStatus?.(listener);
  expect(seen).toEqual([APP_SHARE_STATUS_EVENT]);
  unsubscribe?.();
  expect(removed).toEqual([APP_SHARE_STATUS_EVENT]);

  const functionUnsubscribe = createAppShareNetworkManagement(() => ({
    addListener: () => () => void removed.push("fn"),
  }));
  functionUnsubscribe.subscribeStatus?.(() => {})();
  expect(removed).toContain("fn");

  const withoutEvents = createAppShareNetworkManagement(() => ({}));
  expect(() => withoutEvents.subscribeStatus?.(() => {})()).not.toThrow();

  const throwing = createAppShareNetworkManagement(() => ({
    addListener: () => {
      throw new Error("no events");
    },
  }));
  expect(() => throwing.subscribeStatus?.(() => {})()).not.toThrow();
});
