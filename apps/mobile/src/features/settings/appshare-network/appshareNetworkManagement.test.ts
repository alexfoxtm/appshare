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

  // A record from a retired engine generation carries no sample, even when
  // native still attaches the numbers measured before the generation change.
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
    kind: "local",
    interface: "ethernet",
    localAddress: null,
    peerAddress: null,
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
    stale: false,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
  });
});

it("projects exactly the Android HomePathStatus facts and never invents relay, direct or UDP", async () => {
  // Fixtures mirror HomePathStatus.payload (appshare-lan, Kotlin): {kind,
  // interface, stale} always; numeric LAN addresses only for a fresh local
  // record; rttMs and sampleAgeMs as one measured pair, with a transport only
  // when native truly named it. The producer observes nothing else.
  const pathFor = async (path: unknown) => {
    const management = createAppShareNetworkManagement(() => ({
      call: async () => JSON.stringify({ ok: true, state: "running", peers: [], path }),
    }));
    const read = await management.readStatus();
    if (read.kind !== "status") throw new Error("expected status");
    return read.status.path;
  };
  const honest = (path: unknown) => {
    const text = JSON.stringify(path);
    expect(text).not.toMatch(/relay/i);
    expect(text).not.toMatch(/direct/i);
    expect(text).not.toMatch(/udp/i);
  };

  // A fresh local Wi-Fi or Ethernet record carries the session-open TCP sample.
  for (const [interfaceKind, localAddress, peerAddress, rttMs, sampleAgeMs] of [
    ["wifi", "192.168.1.5", "192.168.1.20", 24, 800],
    ["ethernet", "10.0.0.5", "10.0.0.20", 12, 300],
  ] as const) {
    const path = await pathFor({
      kind: "local",
      interface: interfaceKind,
      stale: false,
      localAddress,
      peerAddress,
      rttMs,
      sampleAgeMs,
      transport: "tcp",
    });
    expect(path).toEqual({
      kind: "local",
      interface: interfaceKind,
      localAddress,
      peerAddress,
      stale: false,
      rttMs,
      sampleAgeMs,
      transport: "tcp",
    });
    honest(path);
  }

  // HomePathFacts.OVERLAY: no interface, address, transport or sample is
  // observed, so every detail but the path kind stays unknown.
  const overlay = await pathFor({ kind: "overlay", interface: "unknown", stale: false });
  expect(overlay).toEqual({
    kind: "overlay",
    interface: "unknown",
    localAddress: null,
    peerAddress: null,
    stale: false,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
  });
  honest(overlay);

  // A retired engine generation is stale: HomePathStatus omits the address
  // and the measured sample even though the link once had them.
  const stale = await pathFor({ kind: "local", interface: "wifi", stale: true });
  expect(stale).toEqual({
    kind: "local",
    interface: "wifi",
    localAddress: null,
    peerAddress: null,
    stale: true,
    rttMs: null,
    sampleAgeMs: null,
    transport: "unknown",
  });
  honest(stale);

  // A regressed age is not an ordered sample: the pair is dropped whole and a
  // named UDP transport never survives it.
  const regressed = await pathFor({
    kind: "local",
    interface: "wifi",
    stale: false,
    localAddress: "192.168.1.5",
    peerAddress: "192.168.1.20",
    rttMs: 31,
    sampleAgeMs: -1,
    transport: "udp",
  });
  expect(regressed.rttMs).toBeNull();
  expect(regressed.sampleAgeMs).toBeNull();
  expect(regressed.transport).toBe("unknown");
  honest(regressed);
});

it("never derives a Mac session from the overlay account or its peer list", async () => {
  const read = async (reply: Record<string, unknown>) => {
    const management = createAppShareNetworkManagement(() => ({
      call: async () => JSON.stringify({ ok: true, state: "running", ...reply }),
    }));
    const result = await management.readStatus();
    if (result.kind !== "status") throw new Error("expected status");
    return result.status;
  };

  // A ready overlay with an online Mac peer is still not a Mac session:
  // peers describe the tailnet, not a connection this device opened.
  const overlayOnly = await read({
    peers: [{ id: "mac-1", name: "Studio Mac", online: true }],
    account: "alex@example.com",
  });
  expect(accountStateOf(overlayOnly)).toBe("signed-in");
  expect(overlayOnly.path.kind).toBe("unknown");
  expect(overlayOnly.path.rttMs).toBeNull();
  expect(overlayOnly.path.sampleAgeMs).toBeNull();

  // The session path is the only Mac-session evidence, and the overlay path
  // still exposes no address or measured sample.
  const overlayPath = await read({
    path: {
      kind: "overlay",
      interface: "unknown",
      localAddress: "100.64.0.5",
      peerAddress: "100.64.0.9",
      stale: false,
      rttMs: 31,
      sampleAgeMs: 500,
      transport: "tcp",
    },
  });
  expect(overlayPath.path.kind).toBe("overlay");
  expect(overlayPath.path.localAddress).toBeNull();
  expect(overlayPath.path.peerAddress).toBeNull();
  expect(overlayPath.path.rttMs).toBeNull();
  expect(overlayPath.path.sampleAgeMs).toBeNull();
  expect(overlayPath.path.transport).toBe("unknown");

  // A retired generation is stale and keeps none of its old metrics.
  const stale = await read({
    path: {
      kind: "local",
      interface: "wifi",
      localAddress: "192.168.1.5",
      peerAddress: "192.168.1.20",
      stale: true,
      rttMs: 24,
      sampleAgeMs: 800,
      transport: "tcp",
    },
  });
  expect(stale.path.stale).toBe(true);
  expect(stale.path.localAddress).toBeNull();
  expect(stale.path.rttMs).toBeNull();
  expect(stale.path.sampleAgeMs).toBeNull();
  expect(stale.path.transport).toBe("unknown");
});
