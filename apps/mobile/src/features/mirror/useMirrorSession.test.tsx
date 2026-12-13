/**
 * Round-3 regressions: the real `useMirrorSession` hook against a
 * controllable fake `AppShareMirror` module — pending shares, delayed
 * getters, same-Mac replacement, loading exit and post-disconnect guard.
 * Bounded promises only; no timers, no network, no native bridge.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type {
  ConnectionState,
  ShareState,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";

// NOTE: no static import of the hook module here. The contract caches the
// native module in module state, so each test resets the registry and
// re-imports the hook — otherwise every test after the first would drive
// the first test's fake through the stale cache.
type UseMirrorSession = typeof import("./useMirrorSession").useMirrorSession;

type Deferred<T> = {
  promise: Promise<T>;
  resolve: (value: T) => void;
  reject: (reason?: unknown) => void;
};

function deferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

type Listener = (payload: never) => void;

const mocks = vi.hoisted(() => ({
  api: null as {
    emit: (event: string, payload: unknown) => void;
    calls: string[];
    flags: { active: boolean };
    rejectShare: { value: unknown };
    attemptCalls: string[];
    currentAttempt: () => string | null;
    takeAttempt: (attempt: string) => void;
    holdConnect: { value: boolean };
    live: { connection: ConnectionState | null };
    snapshot: {
      connection: Deferred<ConnectionState>;
      sources: Deferred<Sources>;
      share: Deferred<ShareState>;
    };
    gates: {
      connect: Deferred<void>;
      shareScreen: Deferred<void>;
      stopSharing: Deferred<void>;
      disconnect: Deferred<void>;
    };
  } | null,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => mocks.api,
  requireNativeView: () => () => null,
}));

const MAC_A = "mac-a";
const connectedA: ConnectionState = {
  phase: "connected",
  macId: MAC_A,
  macName: "Studio",
  owner: "attempt-a",
  route: "network",
};
const closedA: ConnectionState = {
  phase: "closed",
  macId: MAC_A,
  reason: "userDisconnected",
  willRetry: false,
};
const foreignB: ConnectionState = {
  phase: "connected",
  macId: "mac-b",
  macName: "Other",
  owner: "owner-b",
  route: "network",
};
const emptySources: Sources = {
  screen: { offered: false, displays: [], canControl: false },
  window: { offered: false },
  siblings: [],
};

function makeApi() {
  const listeners: Record<string, Listener[]> = {
    onConnectionStateChanged: [],
    onSourcesChanged: [],
    onShareStateChanged: [],
  };
  const calls: string[] = [];
  const attemptCalls: string[] = [];
  let currentAttempt: string | null = "attempt-a";
  const holdConnect = { value: false };
  const flags = { active: true };
  const rejectShare: { value: unknown } = { value: null };
  const live: { connection: ConnectionState | null } = { connection: null };
  const snapshot = {
    connection: deferred<ConnectionState>(),
    sources: deferred<Sources>(),
    share: deferred<ShareState>(),
  };
  const gates = {
    connect: deferred<void>(),
    shareScreen: deferred<void>(),
    stopSharing: deferred<void>(),
    disconnect: deferred<void>(),
  };
  let connectionCalls = 0;
  let focusSequence = 0;
  let currentFocus: string | undefined;
  let onRouteInactive: (() => void) | undefined;
  const api = {
    startDiscovery: async () => {},
    stopDiscovery: async () => {},
    getMacs: async () => [],
    prepareHomeRoute: vi.fn(async (_macId: string, _revision: string) => "attempt-a"),
    connectRoute: async (_macId: string, attempt: string) => {
      calls.push("connect");
      currentAttempt = attempt;
      if (holdConnect.value) await gates.connect.promise;
      return { macId: MAC_A, macName: "Studio" };
    },
    releaseRoute: async (attempt: string) => {
      attemptCalls.push(`release:${attempt}`);
      if (attempt === currentAttempt) currentAttempt = null;
    },
    disconnectRoute: async (owner: string) => {
      attemptCalls.push(`disconnect:${owner}`);
      if (owner !== currentAttempt) return;
      calls.push("disconnect");
      currentAttempt = null;
      await gates.disconnect.promise;
    },
    getConnectionState: () => {
      connectionCalls += 1;
      // First call feeds the mount snapshot; later calls are live checks.
      return connectionCalls === 1 ? snapshot.connection.promise : Promise.resolve(live.connection);
    },
    getSources: () => snapshot.sources.promise,
    beginRouteFocus: () => (currentFocus = `focus-${++focusSequence}`),
    endRouteFocus: (focus: string) => {
      if (currentFocus === focus) currentFocus = undefined;
    },
    subscribeToRouteInactive: (retire: () => void) => {
      onRouteInactive = retire;
      return () => {
        onRouteInactive = undefined;
      };
    },
    blur: () => onRouteInactive?.(),
    shareRoute: async (owner: string, focus: string) => {
      if (owner !== currentAttempt) throw { code: "superseded" };
      calls.push("shareScreen");
      if (rejectShare.value !== null) throw rejectShare.value;
      await gates.shareScreen.promise;
      if (currentFocus !== focus) throw { code: "cancelled" };
    },
    requestWindowChoices: async () => ({
      offerId: "",
      phase: "denied" as const,
      catalog: "running" as const,
      choices: [],
      page: 0,
      pageCount: 0,
    }),
    shareWindowChoice: async () => {},
    shareWindowId: async () => {},
    stopSharingRoute: async (owner: string) => {
      attemptCalls.push(`stopSharing:${owner}`);
      if (owner !== currentAttempt) return;
      calls.push("stopSharing");
      await gates.stopSharing.promise;
    },
    getShareState: () => snapshot.share.promise,
    addListener: (event: string, listener: Listener) => {
      listeners[event]?.push(listener);
      return { remove: () => {} };
    },
    emit: (event: string, payload: unknown) => {
      for (const listener of listeners[event] ?? []) listener(payload as never);
    },
    calls,
    attemptCalls,
    currentAttempt: () => currentAttempt,
    takeAttempt: (attempt: string) => {
      currentAttempt = attempt;
    },
    holdConnect,
    flags,
    rejectShare,
    live,
    snapshot,
    gates,
  };
  mocks.api = api;
  return api;
}

function setup() {
  const api = makeApi();
  let useMirrorSession!: UseMirrorSession;
  const document = { nodeType: 9, addEventListener() {}, removeEventListener() {} };
  const container = {
    nodeType: 1,
    tagName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument: document,
    addEventListener() {},
    removeEventListener() {},
  };
  vi.stubGlobal("document", document);
  vi.stubGlobal("window", { document, HTMLIFrameElement: EventTarget });
  vi.stubGlobal("expo", { getViewConfig: () => ({}) });
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const root = createRoot(container as unknown as HTMLElement);
  let latest: ReturnType<UseMirrorSession> | null = null;
  function Probe() {
    latest = useMirrorSession(MAC_A, "revision-a", api.flags.active, undefined, api.subscribeToRouteInactive);
    return null;
  }
  return {
    api,
    latest: () => {
      if (latest === null) throw new Error("hook never rendered");
      return latest;
    },
    async ready() {
      vi.resetModules();
      ({ useMirrorSession } = await import("./useMirrorSession"));
    },
    async render() {
      await act(async () => {
        root.render(<Probe />);
      });
    },
    async rerender() {
      await act(async () => {
        root.render(<Probe />);
      });
    },
    async settle(promise: Promise<unknown>) {
      await act(async () => {
        await promise;
      });
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

async function resolveSnapshot(input: {
  api: ReturnType<typeof makeApi>;
  connection?: ConnectionState;
  share?: ShareState;
}) {
  const { api, connection = connectedA, share = { phase: "none" } as ShareState } = input;
  await act(async () => {
    api.snapshot.connection.resolve(connection === connectedA ? { phase: "idle" } : connection);
    api.snapshot.sources.resolve(emptySources);
    api.snapshot.share.resolve(share);
  });
  if (connection === connectedA) {
    expect(api.prepareHomeRoute).toHaveBeenCalledExactlyOnceWith(MAC_A, "revision-a");
    await act(async () => api.emit("onConnectionStateChanged", connectedA));
  }
}

it("keeps explicit teardown reachable while a share request awaits its first frame", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  let shareResult: unknown;
  let stopResult: unknown;
  await act(async () => {
    void harness
      .latest()
      .shareRoute({ target: "screen", displayId: "d1" })
      .then((result) => {
        shareResult = result;
      });
    void harness
      .latest()
      .stopAndDisconnect()
      .then((result) => {
        stopResult = result;
      });
  });
  // The stop path must not wait on the pending share: both proceed.
  expect(harness.api.calls).toContain("shareScreen");
  expect(harness.api.calls).toContain("stopSharing");
  await harness.settle(
    (async () => {
      harness.api.gates.stopSharing.resolve();
      harness.api.gates.disconnect.resolve();
      harness.api.gates.shareScreen.resolve();
    })(),
  );
  expect(stopResult).toBeNull();
  // The share still completes afterwards instead of being cancelled.
  expect(shareResult).toEqual({ ok: true });
  expect(harness.api.calls).toEqual(["connect", "shareScreen", "stopSharing", "disconnect"]);
  await harness.dispose();
});

it("opens only the current window offer once when a choice ID is reused", async () => {
  const harness = setup();
  const { api } = harness;
  const publish = (window: Sources["window"]) =>
    act(async () => api.emit("onSourcesChanged", { ...emptySources, window }));
  const offer = (offerId: string): Sources["window"] => ({
    offered: false,
    offer: {
      offerId,
      phase: "ready",
      catalog: "running",
      page: 0,
      pageCount: 1,
      choices: [{ id: "choice", kind: "window", app: "Fixture", title: "Draft" }],
    },
  });
  await harness.ready();
  try {
    await harness.render();
    await resolveSnapshot({ api });
    api.live.connection = connectedA;
    const share = vi.spyOn(api, "shareRoute");
    await publish({ offered: false, devicePicker: true });
    await act(async () => {
      void harness.latest().shareRoute({ target: "macWindow" });
    });
    await publish(offer("first"));
    expect(harness.latest().pendingOffer?.offerId).toBe("first");
    const stalePick = harness.latest().chooseWindow;
    await publish(offer("second"));
    const picture: ShareState = {
      phase: "sharing",
      target: "window",
      app: "Fixture",
      title: "Draft",
      picture: { width: 960, height: 640 },
    };
    vi.spyOn(api, "getShareState").mockResolvedValue(picture);
    await act(async () => {
      void stalePick("choice");
      void harness.latest().chooseWindow("choice");
      void harness.latest().chooseWindow("choice");
      api.gates.shareScreen.resolve();
    });
    expect(share.mock.calls).toEqual([
      ["attempt-a", "focus-1", { target: "macWindow" }],
      ["attempt-a", "focus-1", { target: "windowChoice", offerId: "second", choiceId: "choice" }],
    ]);
    expect(harness.latest().share).toEqual(picture);
    expect(harness.latest().pendingOffer).toBeUndefined();
  } finally {
    await harness.dispose();
  }
});

it("retires both an in-flight share and its exact connected owner on blur", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  const selection = { target: "screen", displayId: "d1" } as const;
  try {
    let result: unknown;
    await act(async () => {
      void harness.latest().shareRoute(selection).then((value) => {
        result = value;
      });
    });
    expect(harness.api.calls).toEqual(["connect", "shareScreen"]);
    // Navigation can blur and refocus before React commits a focus change.
    await act(async () => harness.api.blur());
    await act(async () => harness.api.gates.shareScreen.resolve());
    expect(result).toBeNull();
    expect(harness.latest().connection).toBeNull();
    expect(harness.api.attemptCalls).toEqual(["release:attempt-a"]);
    await act(async () => {
      expect(await harness.latest().shareRoute(selection)).toBeNull();
      harness.latest().reload();
    });
    expect(harness.api.prepareHomeRoute).toHaveBeenCalledOnce();
  } finally {
    await harness.dispose();
  }
});

it("never adopts a same-Mac event that beats a delayed idle getter", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await act(async () => {
    harness.api.emit("onConnectionStateChanged", connectedA);
    harness.api.snapshot.connection.resolve({ phase: "idle" });
    harness.api.snapshot.sources.resolve(emptySources);
    harness.api.snapshot.share.resolve({ phase: "none" } as ShareState);
  });
  expect(harness.latest().connection).toBeNull();
  expect(harness.latest().displaced).toBe(true);
  expect(harness.api.prepareHomeRoute).not.toHaveBeenCalled();
  expect(harness.latest().loading).toBe(false);
  await harness.dispose();
});

it("sends the captured owner when the same Mac reattaches between Stop and Disconnect", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  const token = harness.latest().captureToken();
  let stopPromise!: Promise<string | null>;
  await act(async () => {
    stopPromise = harness.latest().stopAndDisconnect(token);
  });
  expect(harness.api.calls).toEqual(["connect", "stopSharing"]);
  await act(async () => {
    harness.api.takeAttempt("owner-replacement");
    harness.api.emit("onConnectionStateChanged", { ...connectedA, owner: "owner-replacement" });
    harness.api.gates.stopSharing.resolve();
    expect(await stopPromise).toBeNull();
  });
  expect(harness.api.attemptCalls).toEqual(["stopSharing:attempt-a", "release:attempt-a", "disconnect:attempt-a"]);
  expect(harness.api.calls).toEqual(["connect", "stopSharing"]);
  expect(harness.api.currentAttempt()).toBe("owner-replacement");
  await harness.dispose();
});

it("starts no teardown for a foreign connection while snapshot getters hang", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  // Snapshot getters never resolve: the route is still loading.
  harness.api.live.connection = foreignB;
  let stopResult: unknown;
  await harness.settle(
    harness
      .latest()
      .stopAndDisconnect()
      .then((result) => {
        stopResult = result;
      }),
  );
  expect(stopResult).toBe("This Mac is no longer connected. Nothing was sent.");
  expect(harness.api.calls).toEqual([]);
  expect(harness.latest().loading).toBe(true);
  await harness.dispose();
});

it("guards the post-disconnect call: disconnect runs exactly once", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  await harness.settle(
    (async () => {
      harness.api.gates.stopSharing.resolve();
      harness.api.gates.disconnect.resolve();
      expect(await harness.latest().stopAndDisconnect()).toBeNull();
    })(),
  );
  // The native side closed; the route now sees the close.
  harness.api.live.connection = closedA;
  await act(async () => {
    harness.api.emit("onConnectionStateChanged", closedA);
  });
  await harness.settle(
    (async () => {
      expect(await harness.latest().stopAndDisconnect()).toBe(
        "This Mac is no longer connected. Nothing was sent.",
      );
    })(),
  );
  expect(harness.api.calls.filter((call) => call === "disconnect")).toHaveLength(1);
  await harness.dispose();
});

it("survives one rejected getter: the others load and listeners stay live", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await act(async () => {
    harness.api.snapshot.connection.resolve({ phase: "idle" });
    harness.api.snapshot.sources.reject(new Error("locked"));
    harness.api.snapshot.share.resolve({ phase: "none" } as ShareState);
  });
  await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
  expect(harness.latest().connection).toEqual(connectedA);
  expect(harness.latest().error).not.toBeNull();
  await act(async () => {
    harness.api.emit("onShareStateChanged", { phase: "switching" } as ShareState);
  });
  expect(harness.latest().share).toEqual({ phase: "switching" });
  await harness.dispose();
});

const idle: ConnectionState = { phase: "idle" };

it("connects once after the mount snapshot while active", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api, connection: idle });
  expect(harness.api.calls.filter((call) => call === "connect")).toHaveLength(1);
  await act(async () => {
    harness.api.emit("onConnectionStateChanged", { ...connectedA, owner: "attempt-a" });
  });
  harness.api.flags.active = false;
  await harness.rerender();
  expect(harness.api.attemptCalls).toEqual(["release:attempt-a"]);
  harness.api.flags.active = true;
  await harness.rerender();
  // No reconnect on activity changes: one attempt per mount.
  expect(harness.api.calls.filter((call) => call === "connect")).toHaveLength(1);
  await harness.dispose();
  expect(harness.api.attemptCalls).toEqual(["release:attempt-a"]);
});

it("does not revive an inactive View on foreground", async () => {
  const harness = setup();
  await harness.ready();
  harness.api.flags.active = false;
  await harness.render();
  await resolveSnapshot({ api: harness.api, connection: idle });
  expect(harness.api.calls).not.toContain("connect");
  harness.api.flags.active = true;
  await harness.rerender();
  expect(harness.api.calls).not.toContain("connect");
  await harness.dispose();
});

it("leaves a newer viewer alone when the route unmounts", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = foreignB;
  await harness.dispose();
  expect(harness.api.calls).not.toContain("stopSharing");
  expect(harness.api.calls).not.toContain("disconnect");
});

it("shows fixed local copy instead of a bridge message", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  harness.api.rejectShare.value = { code: "homePinMismatch", message: "RAW BRIDGE TEXT" };
  let result: unknown;
  await act(async () => {
    void harness
      .latest()
      .shareRoute({ target: "screen", displayId: "d1" })
      .then((value) => {
        result = value;
      });
  });
  expect(result).toEqual({
    ok: false,
    message: "The Mac’s identity does not match the saved pairing.",
  });
  expect(JSON.stringify(result)).not.toContain("RAW BRIDGE TEXT");
  await harness.dispose();
});

it("releases a dispatched connect on blur before any connection event", async () => {
  const harness = setup();
  await harness.ready();
  harness.api.holdConnect.value = true;
  await harness.render();
  await resolveSnapshot({ api: harness.api, connection: idle });
  expect(harness.api.currentAttempt()).toBe("attempt-a");

  harness.api.flags.active = false;
  await harness.rerender();
  expect(harness.api.attemptCalls).toEqual(["release:attempt-a"]);
  expect(harness.api.currentAttempt()).toBeNull();
  const paused = harness.latest().error;
  await act(async () => harness.api.gates.connect.reject({ code: "cancelled" }));
  expect(harness.latest().error).toBe(paused);
  await harness.dispose();
  expect(harness.api.attemptCalls).toEqual(["release:attempt-a"]);
});

it("withdraws the exact Home refusal on replacement or blur in either delivery order", async () => {
  const refusal = { ...closedA, reason: "refused", message: "RAW BRIDGE TEXT" } as const;
  const failure = { code: "homePinMismatch", message: "RAW BRIDGE TEXT" };
  const title = "The Mac’s identity does not match the saved pairing.";
  for (const order of ["close", "reject"] as const) {
    const harness = setup();
    const { api } = harness;
    api.holdConnect.value = true;
    Object.assign(api, {
      currentHomeRouteFailure: (macId: string, attempt: string) =>
        macId === MAC_A && attempt === "attempt-a" && api.currentAttempt() === attempt
          ? failure.code
          : null,
    });
    await harness.ready();
    try {
      await harness.render();
      await resolveSnapshot({ api, connection: idle });
      const close = () => api.emit("onConnectionStateChanged", refusal);
      const reject = () => api.gates.connect.reject(failure);
      await act(async () => (order === "close" ? close() : reject()));
      expect(harness.latest().error).toBe(title);
      if (order === "close") {
        // B has already failed with identical terminal bytes. No B opening reached JS.
        api.takeAttempt("attempt-b");
        await act(async () => reject());
      } else {
        await act(async () => close());
        expect(harness.latest().error).toBe(title);
        await act(async () => api.blur());
      }
      expect(harness.latest().error).toBeNull();
      await act(async () => close());
      expect(harness.latest().connection).toEqual(order === "close" ? refusal : null);
      expect(harness.latest().error).toBeNull();
      expect(api.calls).toEqual(["connect"]);
      expect(api.attemptCalls).toEqual([]);
    } finally {
      await harness.dispose();
    }
  }
});

it("cannot close a newer same-Mac viewer from stale cleanup", async () => {
  const harness = setup();
  await harness.ready();
  harness.api.holdConnect.value = true;
  await harness.render();
  await resolveSnapshot({ api: harness.api, connection: idle });
  const attempt = harness.api.currentAttempt();
  expect(attempt).not.toBeNull();
  // A newer viewer for the same Mac takes over the native attempt.
  harness.api.takeAttempt("attempt-newer");
  await harness.dispose();
  expect(harness.api.attemptCalls).toEqual([`release:${attempt}`]);
  expect(harness.api.currentAttempt()).toBe("attempt-newer");
  expect(harness.api.calls).not.toContain("stopSharing");
  expect(harness.api.calls).not.toContain("disconnect");
});
