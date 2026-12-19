/**
 * Round-3 regressions: the real `useMirrorSession` hook against a
 * controllable fake `AppShareMirror` module — pending shares, delayed
 * getters, same-Mac replacement, loading exit and post-disconnect guard.
 * Bounded promises only; no timers, no network, no native bridge.
 */

import { act, useState } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type {
  ConnectionState,
  MirrorInputModeSnapshot,
  ShareState,
  Sources,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { Hinge } from "../../native/AndroidHingeObserver";
import { useMirrorPosture } from "./useMirrorPosture";
import type { MirrorRouteInactive } from "./mirrorPresence";

vi.mock("react-native", () => ({
  Platform: { OS: "android", isPad: false },
  useWindowDimensions: () => ({ width: 800, height: 1200, fontScale: 1 }),
}));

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
    planNextAttempt: (attempt: string) => void;
    holdConnect: { value: boolean };
    live: {
      connection: ConnectionState | null;
      share: ShareState | null;
      reads: Deferred<ConnectionState>[];
    };
    shareGates: Deferred<void>[];
    shareChoices: Array<{ gate?: Deferred<void>; error?: unknown }>;
    choiceCalls: Array<{ offerId: string; choiceId: string }>;
    windowRequests: { owner: string; focus: string }[];
    autoConnect: { value: boolean };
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
};
const closedA: ConnectionState = {
  phase: "closed",
  macId: MAC_A,
  reason: "userDisconnected",
};
const foreignB: ConnectionState = {
  phase: "connected",
  macId: "mac-b",
  macName: "Other",
  owner: "owner-b",
};
const emptySources: Sources = {
  screen: { offered: false, displays: [], canControl: false },
  window: { offered: false },
};

function makeApi() {
  const listeners: Record<string, Listener[]> = {
    onConnectionStateChanged: [],
    onSourcesChanged: [],
    onShareStateChanged: [],
    onSlowLinkChanged: [],
    onTextInputFocus: [],
  };
  /** Native subscriptions: a remove that actually detaches, so a leak shows. */
  const listenerStats = { added: 0, removed: 0 };
  const routeInactive = { active: false };
  const calls: string[] = [];
  const attemptCalls: string[] = [];
  let currentAttempt: string | null = null;
  const holdConnect = { value: false };
  const flags = { active: true, foreground: undefined as boolean | undefined };
  const rejectShare: { value: unknown } = { value: null };
  const live: {
    connection: ConnectionState | null;
    share: ShareState | null;
    reads: Deferred<ConnectionState>[];
  } = { connection: null, share: null, reads: [] };
  const shareGates: Deferred<void>[] = [];
  const shareChoices: Array<{ gate?: Deferred<void>; error?: unknown }> = [];
  const choiceCalls: Array<{ offerId: string; choiceId: string }> = [];
  const windowRequests: { owner: string; focus: string }[] = [];
  let nextAttempt: string | null = null;
  const autoConnect = { value: false };
  const focus = { current: undefined as string | undefined, starts: 0, ends: [] as string[] };
  const snapshot = {
    connection: deferred<ConnectionState>(),
    sources: deferred<Sources>(),
    share: deferred<ShareState>(),
  };
  const inputModeCalls: {
    args: [string, string, string, string];
    resolve: (snapshot: MirrorInputModeSnapshot) => void;
    reject: (error: unknown) => void;
  }[] = [];
  const gates = {
    connect: deferred<void>(),
    shareScreen: deferred<void>(),
    windowShare: deferred<void>(),
    stopSharing: deferred<void>(),
    disconnect: deferred<void>(),
  };
  let connectionCalls = 0;
  let focusSequence = 0;
  let onRouteInactive: ((reason: MirrorRouteInactive) => void) | undefined;
  const api = {
    prepareHomeRoute: vi.fn(async (_macId: string, _revision: string) => {
      const attempt = nextAttempt ?? "attempt-a";
      nextAttempt = null;
      return attempt;
    }),
    connectRoute: vi.fn(async (_macId: string, attempt: string, _macName?: string) => {
      calls.push("connect");
      currentAttempt = attempt;
      if (holdConnect.value) await gates.connect.promise;
      // Opt-in: model native publishing the connected event before the call
      // resolves, which the restart's ordering depends on.
      if (autoConnect.value) {
        for (const listener of listeners.onConnectionStateChanged ?? [])
          listener({ ...connectedA, owner: attempt } as never);
      }
      return { macId: MAC_A, macName: "Studio" };
    }),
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
      if (connectionCalls === 1) return snapshot.connection.promise;
      const read = live.reads.shift();
      return read ? read.promise : Promise.resolve(live.connection);
    },
    getSources: () => snapshot.sources.promise,
    beginRouteFocus: () => {
      focus.starts += 1;
      focus.current = `focus-${++focusSequence}`;
      return focus.current;
    },
    endRouteFocus: (ended: string) => {
      focus.ends.push(ended);
      if (focus.current === ended) focus.current = undefined;
    },
    subscribeToRouteInactive: (retire: (reason: MirrorRouteInactive) => void) => {
      onRouteInactive = retire;
      routeInactive.active = true;
      return () => {
        onRouteInactive = undefined;
        routeInactive.active = false;
      };
    },
    blur: () => onRouteInactive?.("blur"),
    shareRoute: async (
      owner: string,
      focusId: string,
      selection?: { target?: string; offerId?: string; choiceId?: string },
    ) => {
      if (owner !== currentAttempt) throw { code: "superseded" };
      if (selection?.target === "macWindow") {
        calls.push("shareMacWindow");
        windowRequests.push({ owner, focus: focusId });
        // Native keeps this request open through the chooser.
        await gates.windowShare.promise;
        return;
      }
      if (selection?.target === "windowChoice") {
        choiceCalls.push({
          offerId: selection.offerId ?? "",
          choiceId: selection.choiceId ?? "",
        });
        const scripted = shareChoices.shift();
        if (scripted?.gate) await scripted.gate.promise;
        if (scripted?.error !== undefined) throw scripted.error;
        return;
      }
      calls.push("shareScreen");
      if (rejectShare.value !== null) throw rejectShare.value;
      await (shareGates.shift() ?? gates.shareScreen).promise;
      if (focus.current !== focusId) throw { code: "cancelled" };
    },
    requestRouteControl: vi.fn(async (_owner: string, _focus: string, _revision: string) => {}),
    takeRouteControl: vi.fn(async (_owner: string, _focus: string) => {}),
    stopRouteControl: vi.fn(async (_owner: string, _focus: string, _revision: string) => {}),
    setRouteKeyboard: vi.fn(
      async (_owner: string, _focus: string, _visible: boolean, _revision: string) => {},
    ),
    dismissKeyboard: vi.fn(async () => {}),
    sendRouteKey: vi.fn(
      async (
        _owner: string,
        _focus: string,
        _hidUsage: number,
        _modifiers: number,
        _revision: string,
      ) => {},
    ),
    sendRouteText: vi.fn(
      async (_owner: string, _focus: string, _text: string, _revision: string) => {},
    ),
    setMirrorAudio: vi.fn(
      async (
        _owner: string,
        _focus: string,
        _revision: string,
        _feature: string,
        _enabled: boolean,
      ) => {},
    ),
    setRouteInputMode: vi.fn(
      (owner: string, focus: string, mode: string, revision: string) =>
        new Promise<MirrorInputModeSnapshot>((resolve, reject) => {
          inputModeCalls.push({ args: [owner, focus, mode, revision], resolve, reject });
        }),
    ),
    inputModeCalls,
    shareWindowChoice: async () => {},
    shareWindowId: async () => {},
    stopSharingRoute: async (owner: string) => {
      attemptCalls.push(`stopSharing:${owner}`);
      if (owner !== currentAttempt) return;
      calls.push("stopSharing");
      await gates.stopSharing.promise;
    },
    getShareState: () => (live.share ? Promise.resolve(live.share) : snapshot.share.promise),
    addListener: (event: string, listener: Listener) => {
      listeners[event]?.push(listener);
      listenerStats.added += 1;
      let live = true;
      return {
        remove: () => {
          if (!live) return;
          live = false;
          listenerStats.removed += 1;
          const index = listeners[event]?.indexOf(listener) ?? -1;
          if (index >= 0) listeners[event]!.splice(index, 1);
        },
      };
    },
    listenerCount: () =>
      Object.values(listeners).reduce((count, entries) => count + entries.length, 0),
    listenerStats,
    routeInactiveActive: () => routeInactive.active,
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
    focus,
    rejectShare,
    live,
    shareGates,
    shareChoices,
    choiceCalls,
    snapshot,
    gates,
    windowRequests,
    autoConnect,
    planNextAttempt: (attempt: string) => {
      nextAttempt = attempt;
    },
  };
  mocks.api = api;
  return api;
}

function setup(
  options: {
    posture?: boolean;
    resume?: boolean;
    manualResume?: boolean;
    keyboardAutomatically?: boolean;
  } = {},
) {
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
  let setHinge: ((hinge: Hinge | null) => void) | null = null;
  const open = () =>
    useMirrorSession(
      MAC_A,
      "revision-a",
      api.flags.active,
      undefined,
      api.subscribeToRouteInactive,
      false,
      undefined,
      options.resume && options.manualResume !== true ? "window" : undefined,
      // Undefined keeps the hook's own default (foreground follows active).
      api.flags.foreground,
      { maxFrameRate: 0, maxStreamLongEdge: 0 },
      undefined,
      options.resume === true,
      "Studio",
      options.keyboardAutomatically,
    );
  function PlainProbe() {
    latest = open();
    return null;
  }
  function PostureProbe() {
    const [hinge, updateHinge] = useState<Hinge | null>(null);
    setHinge = updateHinge;
    useMirrorPosture(null, hinge);
    latest = open();
    return null;
  }
  const Probe = options.posture ? PostureProbe : PlainProbe;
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
    async fold(next: Hinge | null) {
      act(() => setHinge?.(next));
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

it("connects with the saved Mac's name, never its raw id", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  expect(harness.api.connectRoute).toHaveBeenCalledWith(MAC_A, "attempt-a", "Studio");
  await harness.dispose();
});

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
  // The teardown slot is taken synchronously: the share's pending ownership
  // read is fenced off instead of dispatching, and the stop never waits on it.
  expect(harness.api.calls).not.toContain("shareScreen");
  expect(harness.api.calls).toContain("stopSharing");
  await harness.settle(
    (async () => {
      harness.api.gates.stopSharing.resolve();
      harness.api.gates.disconnect.resolve();
      harness.api.gates.shareScreen.resolve();
    })(),
  );
  expect(stopResult).toBeNull();
  // The fenced share settles quietly instead of starting late.
  expect(shareResult).toBeNull();
  expect(harness.api.calls).toEqual(["connect", "stopSharing", "disconnect"]);
  await harness.dispose();
});

it("names the picked display while its start runs and drops it when the request settles", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" }, "Desk");
  });
  // The name comes from the pick, not from a retained native share, and lives
  // exactly as long as the request.
  expect(harness.latest().openingTo).toBe("Desk");
  await harness.settle(
    (async () => {
      harness.api.gates.shareScreen.resolve();
    })(),
  );
  expect(harness.latest().openingTo).toBeNull();
  await harness.dispose();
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
      void harness
        .latest()
        .shareRoute(selection)
        .then((value) => {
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
  expect(harness.api.attemptCalls).toEqual([
    "stopSharing:attempt-a",
    "release:attempt-a",
    "disconnect:attempt-a",
  ]);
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
      // Already closed: leaving is the outcome, not a failed send.
      expect(await harness.latest().stopAndDisconnect()).toBeNull();
    })(),
  );
  expect(harness.api.calls.filter((call) => call === "disconnect")).toHaveLength(1);
  await harness.dispose();
});

it("keeps a user's leave through a retry that changes the link under it", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  // The confirmation captured this token, then the link dropped and native
  // started a retry: the captured generation no longer matches.
  const token = harness.latest().captureToken();
  await act(async () => {
    harness.api.emit("onConnectionStateChanged", {
      phase: "reconnecting",
      macId: MAC_A,
      attempt: 2,
    });
  });

  let stopPromise!: Promise<string | null>;
  await act(async () => {
    stopPromise = harness.latest().stopAndDisconnect(token);
  });
  await harness.settle(
    (async () => {
      harness.api.gates.stopSharing.resolve();
      harness.api.gates.disconnect.resolve();
      expect(await stopPromise).toBeNull();
    })(),
  );
  expect(harness.api.attemptCalls).toEqual(["stopSharing:attempt-a", "disconnect:attempt-a"]);
  expect(harness.latest().leaving).toBe(true);
  await harness.dispose();
});

it("still reports a native failure during teardown", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  harness.api.stopSharingRoute = async () => {
    throw { code: "notConnected", message: "raw bridge text" };
  };

  let result: unknown;
  await harness.settle(
    harness
      .latest()
      .stopAndDisconnect()
      .then((message) => {
        result = message;
      }),
  );
  expect(result).toBe("Not connected to this Mac.");
  // A failed teardown keeps the normal recovery surface.
  expect(harness.latest().leaving).toBe(false);
  expect(harness.api.calls.filter((call) => call === "disconnect")).toHaveLength(0);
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
    harness.api.emit("onShareStateChanged", { phase: "starting", target: "screen" } as ShareState);
  });
  expect(harness.latest().share).toEqual({ phase: "starting", target: "screen" });
  await harness.dispose();
});

it("marks a Mac busy on its busy goodbye and clears it when this device connects", async () => {
  const harness = setup();
  await harness.ready();
  // The same fresh module instance the hook imported.
  const busy = await import("./macBusy");
  await harness.render();
  await resolveSnapshot({ api: harness.api, connection: idle });
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", { ...closedA, reason: "busy" }),
  );
  expect(busy.isMacBusy(MAC_A)).toBe(true);
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", { ...connectedA, owner: "attempt-a" }),
  );
  expect(busy.isMacBusy(MAC_A)).toBe(false);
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

it("shows the native slow-link line only while the link is live", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api, share: sharingD1 });
  expect(harness.latest().slowLink).toBe(false);
  await act(async () => harness.api.emit("onSlowLinkChanged", { slow: true }));
  expect(harness.latest().slowLink).toBe(true);
  // A reconnect is a new link: the line clears even before native says so.
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "reconnecting",
      macId: MAC_A,
      attempt: 1,
    }),
  );
  expect(harness.latest().slowLink).toBe(false);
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

/**
 * The Mirror start's own refusal record: native stores one start outcome for
 * the exact attempt and JS names it. Every outcome has its own line; an
 * unknown or throwing reader is dropped instead of shown as a code.
 */
it("records a Mirror start refusal and names every outcome with its own line", async () => {
  const outcomes = [
    ["emptyOffer", "The Mac is not offering a mirror right now."],
    ["offerTimeout", "No screen offer arrived in time. Check AppShare on your Mac and try again."],
    ["screenLocked", "Check that your Mac is unlocked and try again."],
    [
      "homeRouteUnavailable",
      "Couldn’t reach this Mac. Check Wi-Fi or sign in to AppShare Network on both devices.",
    ],
    [
      "homeProtocolMismatch",
      "The connection protocol didn’t match. Update AppShare on both devices and try again.",
    ],
  ] as const;
  const lines = new Set<string>();
  for (const [outcome, text] of outcomes) {
    const harness = setup();
    const { api } = harness;
    api.holdConnect.value = true;
    Object.assign(api, {
      currentMirrorStartOutcome: (macId: string, attempt: string) =>
        macId === MAC_A && attempt === "attempt-a" && api.currentAttempt() === attempt
          ? outcome
          : null,
    });
    await harness.ready();
    try {
      await harness.render();
      await resolveSnapshot({ api, connection: idle });
      // The Mac refused the start; the close carries no owner.
      await act(async () =>
        api.emit("onConnectionStateChanged", { ...closedA, reason: "refused" }),
      );
      // The outcome is what the start line says, not the generic close copy.
      expect(harness.latest().error).toBe(text);
      expect(harness.latest().error).not.toBe("The mirror connection closed.");
      // The record is live: a blur retires the exact refusal.
      await act(async () => api.blur());
      expect(harness.latest().error).toBeNull();
      // Guards: a real sentence per outcome, never the raw code or the
      // generic fallback, and no two outcomes share a line.
      expect(text).not.toContain(outcome);
      expect(text).not.toBe("Something went wrong.");
      expect(lines.has(text)).toBe(false);
      lines.add(text);
    } finally {
      await harness.dispose();
    }
  }
  expect(lines.size).toBe(outcomes.length);
});

it("drops an unknown or throwing Mirror start outcome instead of naming it", async () => {
  const readers = [
    () => "notAStartOutcome",
    () => {
      throw new Error("bridge failure");
    },
  ];
  for (const reader of readers) {
    const harness = setup();
    const { api } = harness;
    api.holdConnect.value = true;
    Object.assign(api, { currentMirrorStartOutcome: reader });
    await harness.ready();
    try {
      await harness.render();
      await resolveSnapshot({ api, connection: idle });
      await act(async () =>
        api.emit("onConnectionStateChanged", { ...closedA, reason: "refused" }),
      );
      // The reader is normalized at the contract boundary: no code, no line,
      // and nothing named from the bridge.
      expect(harness.latest().error).toBeNull();
      expect(JSON.stringify(harness.latest())).not.toContain("notAStartOutcome");
      expect(JSON.stringify(harness.latest())).not.toContain("bridge failure");
    } finally {
      await harness.dispose();
    }
  }
});

/**
 * `isControlRevision` accepts only a canonical lowercase UUIDv4, so each
 * distinct consent presentation needs a distinct valid revision.
 */
function controlRevisionOf(digit: number): string {
  const d = String(digit);
  return `${d.repeat(8)}-${d.repeat(4)}-4${d.repeat(3)}-8${d.repeat(3)}-${d.repeat(12)}`;
}

const controlDisplays = [
  { id: "d1", name: "Studio" },
  { id: "d2", name: "Desk" },
];

function screenSources(input: {
  controlState?: "available" | "pending" | "active";
  controlRevision?: string;
  controlKeyboard?: boolean;
  currentDisplayId?: string;
}): Sources {
  return {
    screen: {
      offered: true,
      canControl: true,
      displays: controlDisplays,
      ...input,
    },
    window: { offered: false },
  };
}

const sharingD1: ShareState = {
  phase: "sharing",
  target: "screen",
  displayId: "d1",
  picture: { width: 900, height: 600 },
};

/** Bring the session to an active control grant with the given revision. */
async function reachActiveControl(harness: ReturnType<typeof setup>, revision: string) {
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
  });
  await act(async () => {
    harness.api.emit("onShareStateChanged", sharingD1);
    harness.api.gates.shareScreen.resolve();
  });
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "active", controlRevision: revision, controlKeyboard: false }),
    ),
  );
}

it("asks once per available offer and never twice for a republished revision", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  const revision1 = controlRevisionOf(1);

  // One explicit screen open arms the one-shot display start.
  let openResult: unknown;
  await act(async () => {
    void harness
      .latest()
      .shareRoute({ target: "screen", displayId: "d1" })
      .then((result) => {
        openResult = result;
      });
  });
  expect(harness.api.calls).toEqual(["connect", "shareScreen"]);
  await act(async () => {
    harness.api.emit("onShareStateChanged", sharingD1);
    harness.api.gates.shareScreen.resolve();
  });
  expect(openResult).toEqual({ ok: true });
  expect(harness.api.requestRouteControl).not.toHaveBeenCalled();

  // First available offer: exactly one automatic ask with the drawn revision.
  const available = screenSources({ controlState: "available", controlRevision: revision1 });
  await act(async () => harness.api.emit("onSourcesChanged", available));
  expect(harness.api.requestRouteControl).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    revision1,
  );
  expect(harness.latest().control.phase).toBe("requesting");

  // A duplicate republish is the same offer, not a new one.
  await act(async () => harness.api.emit("onSourcesChanged", { ...available }));
  expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);

  // The same ask moving to pending and active keeps its single call.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "pending", controlRevision: revision1 }),
    ),
  );
  expect(harness.latest().control.phase).toBe("pending");
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({
        controlState: "active",
        controlRevision: revision1,
        controlKeyboard: false,
      }),
    ),
  );
  expect(harness.latest().control.phase).toBe("active");
  expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);

  // The public snapshot no longer exposes any request affordance.
  const session = harness.latest() as unknown as Record<string, unknown>;
  for (const removed of [
    "canRequestMirrorControl",
    "requestMirrorControl",
    "request",
    "canRequest",
    "stop",
    "canStop",
  ]) {
    expect(session).not.toHaveProperty(removed);
  }
  const control = harness.latest().control as unknown as Record<string, unknown>;
  for (const removed of ["request", "canRequest", "stop", "canStop"]) {
    expect(control).not.toHaveProperty(removed);
  }
  await harness.dispose();
});

it("backs off 1 s, 2 s then 5 s while the Mac keeps refusing, and resets after a held grant", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    // A grant held for a second is a real grant: its end asks at once.
    await act(async () => {
      vi.advanceTimersByTime(1_500);
    });
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
      ),
    );
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
    expect(harness.api.requestRouteControl).toHaveBeenLastCalledWith(
      "attempt-a",
      "focus-1",
      controlRevisionOf(2),
    );

    // Each refused ask returns a fresh offer; the next ask waits 1 s, 2 s, 5 s.
    for (const [step, digit, wait] of [
      [1, 3, 1_000],
      [2, 4, 2_000],
      [3, 5, 5_000],
    ] as const) {
      await act(async () =>
        harness.api.emit(
          "onSourcesChanged",
          screenSources({ controlState: "available", controlRevision: controlRevisionOf(digit) }),
        ),
      );
      expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(step);
      await act(async () => {
        vi.advanceTimersByTime(wait - 1);
      });
      expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(step);
      await act(async () => {
        vi.advanceTimersByTime(1);
      });
      expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(step + 1);
      expect(harness.api.requestRouteControl).toHaveBeenLastCalledWith(
        "attempt-a",
        "focus-1",
        controlRevisionOf(digit),
      );
    }

    // A duplicate republish of the waiting revision neither doubles nor resets.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(5) }),
      ),
    );
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(4);

    // A grant resets the wait: once held, the next offer asks at once.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({
          controlState: "active",
          controlRevision: controlRevisionOf(5),
          controlKeyboard: false,
        }),
      ),
    );
    await act(async () => {
      vi.advanceTimersByTime(1_500);
    });
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(6) }),
      ),
    );
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(5);
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("counts a grant lost within a second as a failed ask instead of looping", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    // Lost at once: the next ask waits instead of taking control back.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
      ),
    );
    expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
    await act(async () => {
      vi.advanceTimersByTime(1_000);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledExactlyOnceWith(
      "attempt-a",
      "focus-1",
      controlRevisionOf(2),
    );
    // A second short grant escalates the wait instead of repeating 1 s.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({
          controlState: "active",
          controlRevision: controlRevisionOf(2),
          controlKeyboard: false,
        }),
      ),
    );
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(3) }),
      ),
    );
    await act(async () => {
      vi.advanceTimersByTime(1_999);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
    await act(async () => {
      vi.advanceTimersByTime(1);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(2);
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("asks again when an ask fails and leaves the same offer standing", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    await act(async () => {
      vi.advanceTimersByTime(1_500);
    });
    harness.api.requestRouteControl.mockRejectedValueOnce(new Error("link busy"));
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
      ),
    );
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
    // Nothing is republished: the failure alone has to bring the next ask.
    await act(async () => {
      vi.advanceTimersByTime(999);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
    await act(async () => {
      vi.advanceTimersByTime(1);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(2);
    expect(harness.api.requestRouteControl).toHaveBeenLastCalledWith(
      "attempt-a",
      "focus-1",
      controlRevisionOf(2),
    );
    await act(async () => {
      vi.advanceTimersByTime(10_000);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(2);
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("stops asking after a few refusals of one offer and starts over on a new one or a return", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    await act(async () => {
      vi.advanceTimersByTime(1_500);
    });
    // Every ask on this offer fails; the Mac keeps the same offer standing.
    harness.api.requestRouteControl.mockRejectedValue(new Error("link busy"));
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
      ),
    );
    // The ladder runs once: immediate, 1 s, 2 s, 5 s.
    for (const wait of [1_000, 2_000, 5_000]) {
      await act(async () => {
        vi.advanceTimersByTime(wait);
      });
    }
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(4);
    // The budget is spent: the same offer asks nothing more.
    await act(async () => {
      vi.advanceTimersByTime(60_000);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(4);
    // The app coming back is a fresh episode: one more ask. A transient
    // interruption (notification panel) keeps the route in the foreground.
    harness.api.flags.foreground = true;
    harness.api.flags.active = false;
    await harness.rerender();
    harness.api.flags.active = true;
    await harness.rerender();
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(5);
    // A new offer revision is too, on its own backoff step.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(3) }),
      ),
    );
    await act(async () => {
      vi.advanceTimersByTime(5_000);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(6);
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

function heldSources(controlHold: "taken" | "stopped"): Sources {
  const held = screenSources({ currentDisplayId: "d1" });
  return { ...held, screen: { ...held.screen, canControl: false, controlHold } };
}

it("leaves control with the other device until its own person touches, then takes it once", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    const advance = (ms: number) => act(async () => void vi.advanceTimersByTime(ms));
    const emit = (sources: Sources) =>
      act(async () => harness.api.emit("onSourcesChanged", sources));
    await emit(heldSources("taken"));
    expect(harness.latest().control.hold).toBeNull();
    await advance(999);
    expect(harness.latest().control.hold).toBeNull();
    await advance(1);
    expect(harness.latest().control.hold).toBe("taken");

    // A minute of republished lists and a background reconnect are not a touch.
    for (let second = 0; second < 60; second += 1) {
      if (second === 30) {
        await act(async () => {
          harness.api.emit("onShareStateChanged", { phase: "reconnecting", target: "screen" });
        });
        await act(async () => harness.api.emit("onShareStateChanged", sharingD1));
      }
      await emit(heldSources("taken"));
      await advance(1_000);
    }
    expect(harness.api.takeRouteControl).not.toHaveBeenCalled();
    expect(harness.api.requestRouteControl).not.toHaveBeenCalled();

    // A burst of touches is one claim; the next is allowed a second later.
    await act(async () => {
      void harness.latest().control.take();
      void harness.latest().control.take();
    });
    await advance(999);
    await act(async () => void harness.latest().control.take());
    expect(harness.api.takeRouteControl).toHaveBeenCalledExactlyOnceWith("attempt-a", "focus-1");
    await advance(1);
    await act(async () => void harness.latest().control.take());
    expect(harness.api.takeRouteControl).toHaveBeenCalledTimes(2);

    // The offer a claim earns is asked for at once, and the line goes.
    await emit(screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }));
    expect(harness.api.requestRouteControl).toHaveBeenCalledExactlyOnceWith(
      "attempt-a",
      "focus-1",
      controlRevisionOf(2),
    );
    expect(harness.latest().control.hold).toBeNull();
    await act(async () => void harness.latest().control.take());
    expect(harness.api.takeRouteControl).toHaveBeenCalledTimes(2);

    // Losing that grant within a second does not slow the next touch down.
    await advance(400);
    await emit(screenSources({ controlState: "active", controlRevision: controlRevisionOf(2) }));
    await advance(700);
    await emit(heldSources("taken"));
    await act(async () => void harness.latest().control.take());
    expect(harness.api.takeRouteControl).toHaveBeenCalledTimes(3);
    await emit(screenSources({ controlState: "available", controlRevision: controlRevisionOf(3) }));
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(2);
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("never takes control back after the Mac stopped it", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    await act(async () => harness.api.emit("onSourcesChanged", heldSources("stopped")));
    await act(async () => void vi.advanceTimersByTime(1_000));
    expect(harness.latest().control.hold).toBe("stopped");
    await act(async () => void harness.latest().control.take());
    expect(harness.api.takeRouteControl).not.toHaveBeenCalled();
    expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it.each(["taken", "stopped"] as const)(
  "spends a Mirror opened by hand on the first answer: %s",
  async (first) => {
    vi.useFakeTimers();
    try {
      const harness = setup();
      await harness.ready();
      await harness.render();
      await resolveSnapshot({ api: harness.api });
      harness.api.live.connection = connectedA;
      await act(async () => {
        void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
      });
      // The list and the picture both arrive before the open settles.
      await act(async () => {
        harness.api.emit("onSourcesChanged", heldSources(first));
        harness.api.emit("onShareStateChanged", sharingD1);
      });
      await act(async () => harness.api.gates.shareScreen.resolve());
      const claims = first === "taken" ? 1 : 0;
      expect(harness.api.takeRouteControl).toHaveBeenCalledTimes(claims);
      await act(async () => void vi.advanceTimersByTime(5_000));
      await act(async () => harness.api.emit("onSourcesChanged", heldSources("taken")));
      await act(async () => void vi.advanceTimersByTime(5_000));
      expect(harness.api.takeRouteControl).toHaveBeenCalledTimes(claims);
      await harness.dispose();
    } finally {
      vi.useRealTimers();
    }
  },
);

it("sends no input without a control grant, even when a picture is shared", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
  });
  await act(async () => {
    harness.api.emit("onShareStateChanged", sharingD1);
    harness.api.gates.shareScreen.resolve();
  });
  const noControl = screenSources({});
  await act(async () =>
    harness.api.emit("onSourcesChanged", {
      ...noControl,
      screen: { ...noControl.screen, canControl: false },
    }),
  );
  // The viewer can prepare Trackpad locally even if the Mac offers no control.
  expect(harness.latest().control.phase).not.toBe("active");
  expect(harness.latest().control.keys).toBeNull();
  const preference = harness.latest().control.inputMode;
  if (!preference) throw new Error("missing local input preference");
  await act(async () => {
    await preference.select("touchpad");
  });
  expect(harness.latest().control.inputMode?.mode).toBe("touchpad");
  expect(harness.api.setRouteInputMode).not.toHaveBeenCalled();
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
  await harness.dispose();
});

it("asks again by itself after a revoke and keeps the viewer's input preference", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await harness.ready();
    await harness.render();
    await resolveSnapshot({ api: harness.api });
    harness.api.live.connection = connectedA;
    const revision1 = controlRevisionOf(1);
    const revision2 = controlRevisionOf(2);
    await act(async () => {
      void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
    });
    await act(async () => {
      harness.api.emit("onShareStateChanged", sharingD1);
      harness.api.gates.shareScreen.resolve();
    });
    // A control-capable Mac offers input: the explicit open asks exactly once.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: revision1 }),
      ),
    );
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
    const preference = harness.latest().control.inputMode;
    if (!preference) throw new Error("missing local input preference");
    await act(async () => {
      await preference.select("touchpad");
    });
    expect(harness.latest().control.inputMode?.mode).toBe("touchpad");
    expect(harness.api.setRouteInputMode).not.toHaveBeenCalled();
    // The Mac grants it: input is live.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({
          controlState: "active",
          controlRevision: revision1,
          controlKeyboard: false,
        }),
      ),
    );
    expect(harness.latest().control.phase).toBe("active");
    expect(harness.api.setRouteInputMode).toHaveBeenCalledExactlyOnceWith(
      "attempt-a",
      "focus-1",
      "touchpad",
      revision1,
    );
    await act(async () => {
      harness.api.inputModeCalls[0]!.resolve({
        mode: "touchpad",
        requested: "touchpad",
        available: ["directTouch", "touchpad"],
      });
    });
    expect(harness.latest().control.inputMode?.mode).toBe("touchpad");
    // The Mac revokes it and offers input again: the phone asks again by
    // itself, after the 1 s backoff a just-lost grant earns.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: revision2 }),
      ),
    );
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
    await act(async () => {
      vi.advanceTimersByTime(1_000);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(2);
    expect(harness.api.requestRouteControl).toHaveBeenLastCalledWith(
      "attempt-a",
      "focus-1",
      revision2,
    );
    expect(harness.api.setRouteInputMode).toHaveBeenCalledTimes(1);
    expect(harness.latest().control.inputMode?.mode).toBe("touchpad");
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("does not retry a rejected Trackpad preference on the same grant", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const revision = controlRevisionOf(2);
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: revision }),
    ),
  );
  const preference = harness.latest().control.inputMode;
  if (!preference) throw new Error("missing local input preference");
  await act(async () => {
    await preference.select("touchpad");
  });
  const grant = screenSources({ controlState: "active", controlRevision: revision });
  await act(async () => harness.api.emit("onSourcesChanged", grant));
  await act(async () => {
    harness.api.inputModeCalls[0]!.reject({ code: "notOffered" });
  });
  await act(async () => harness.api.emit("onSourcesChanged", grant));
  expect(harness.api.setRouteInputMode).toHaveBeenCalledTimes(1);
  expect(harness.latest().control.inputMode).toMatchObject({
    mode: "directTouch",
    canSelect: true,
  });
  await harness.dispose();
});

it("selects the input mode on the live grant and paints only the native answer", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const control = harness.latest().control;
  expect(control.phase).toBe("active");
  const inputMode = control.inputMode;
  if (!inputMode) throw new Error("input mode was not offered");
  expect(inputMode).toMatchObject({ mode: "directTouch", pending: false, canSelect: true });

  let result: string | null | undefined;
  await act(async () => {
    void inputMode.select("touchpad").then((message) => {
      result = message;
    });
  });
  expect(harness.api.setRouteInputMode).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    "touchpad",
    controlRevisionOf(1),
  );
  // The ask is not painted: the switch keeps the actual mode and disables.
  expect(harness.latest().control.inputMode).toMatchObject({
    mode: "directTouch",
    pending: true,
    canSelect: false,
  });

  await act(async () => {
    harness.api.inputModeCalls[0]!.resolve({
      mode: "touchpad",
      requested: "touchpad",
      available: ["directTouch", "touchpad"],
    });
  });
  expect(result).toBeNull();
  expect(harness.latest().control.inputMode).toMatchObject({
    mode: "touchpad",
    pending: false,
    canSelect: true,
  });
  await harness.dispose();
});

it("drops an input-mode answer once the control presentation changed", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const inputMode = harness.latest().control.inputMode;
  if (!inputMode) throw new Error("input mode was not offered");
  await act(async () => {
    void inputMode.select("touchpad");
  });
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({
        controlState: "active",
        controlRevision: controlRevisionOf(2),
        controlKeyboard: false,
      }),
    ),
  );
  await act(async () => {
    harness.api.inputModeCalls[0]!.resolve({
      mode: "touchpad",
      requested: "touchpad",
      available: ["directTouch", "touchpad"],
    });
  });
  // The stale answer painted nothing; the new presentation starts at Direct Touch.
  expect(harness.latest().control.inputMode).toMatchObject({
    mode: "directTouch",
    pending: false,
    canSelect: true,
  });
  await harness.dispose();
});

it("sends the keyboard intent it drew instead of inverting at delivery", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  expect(harness.latest().control.keyboardVisible).toBe(false);

  await act(async () => {
    void harness.latest().control.setKeyboard(true);
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenLastCalledWith(
    "attempt-a",
    "focus-1",
    true,
    controlRevisionOf(1),
  );

  // The Mac confirms the responder: the same control now draws Hide.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({
        controlState: "active",
        controlRevision: controlRevisionOf(1),
        controlKeyboard: true,
      }),
    ),
  );
  expect(harness.latest().control.keyboardVisible).toBe(true);
  await act(async () => {
    void harness.latest().control.setKeyboard(false);
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenLastCalledWith(
    "attempt-a",
    "focus-1",
    false,
    controlRevisionOf(1),
  );
  expect(harness.api.dismissKeyboard).not.toHaveBeenCalled();
  await harness.dispose();
});

it("surfaces a native keyboard refusal instead of a silent toggle", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  harness.api.setRouteKeyboard.mockRejectedValueOnce({
    code: "keyboardUnavailable",
    message: "The keyboard did not open.",
  });
  await act(async () => {
    expect(await harness.latest().control.setKeyboard(true)).toBe(
      "The keyboard didn’t open. Try again.",
    );
  });
  await harness.dispose();
});

it("names the reason when a stale Show can no longer reach its grant", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const staleShow = harness.latest().control.setKeyboard;
  // The Mac retires consent: the grant the press was drawn for is gone.
  await act(async () => {
    harness.api.emit("onSourcesChanged", screenSources({ controlKeyboard: false }));
  });
  await act(async () => {
    expect(await staleShow(true)).toBe("The keyboard didn’t open. Try again.");
  });
  expect(harness.api.setRouteKeyboard).not.toHaveBeenCalled();
  await harness.dispose();
});

it("dismisses the phone keyboard after control ends without asking the Mac", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));

  // Stop, withdrawal or sync loss: the Mac no longer offers control.
  await act(async () => {
    harness.api.emit("onSourcesChanged", screenSources({ controlKeyboard: false }));
  });
  expect(harness.latest().control.phase).not.toBe("active");

  const oldHide = harness.latest().control.setKeyboard;
  harness.api.takeAttempt("attempt-b");
  await act(async () => {
    void oldHide(false);
  });
  expect(harness.api.dismissKeyboard).toHaveBeenCalledTimes(1);
  expect(harness.api.dismissKeyboard).toHaveBeenCalledWith("attempt-a");
  expect(harness.api.setRouteKeyboard).not.toHaveBeenCalled();

  // Sending input still needs the Mac's grant: a Show does nothing here.
  await act(async () => {
    void harness.latest().control.setKeyboard(true);
  });
  expect(harness.api.setRouteKeyboard).not.toHaveBeenCalled();
  await harness.dispose();
});

it("pins the keyboard and Keys through Stop and a fresh approval, then one tap enters", async () => {
  const harness = setup();
  const revision1 = controlRevisionOf(1);
  const revision2 = controlRevisionOf(2);
  await reachActiveControl(harness, revision1);

  // The Mac confirmed its responder: the keyboard is mounted and Keys can act.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "active", controlRevision: revision1, controlKeyboard: true }),
    ),
  );
  expect(harness.latest().control.keyboardVisible).toBe(true);
  expect(harness.latest().control.keys).toMatchObject({ disabled: false });

  // One tap on the mounted keyboard control sends exactly one native intent.
  await act(async () => {
    expect(await harness.latest().control.setKeyboard(true)).toBeNull();
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledTimes(1);

  // A display switch first Stops the active grant. Hold the native stop so the
  // in-flight state is observable, exactly as it is between press and answer.
  const stopped = deferred<void>();
  harness.api.stopRouteControl.mockImplementationOnce(async () => {
    await stopped.promise;
  });
  let switching: Promise<unknown> | undefined;
  await act(async () => {
    switching = harness.latest().selectDisplay("d2", "Desk", () => true);
    await Promise.resolve();
  });
  expect(harness.api.stopRouteControl).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    revision1,
  );
  // Immediately after Stop the drawn keyboard is off, and Keys stays present
  // but disabled: the row never jumps while the person aims.
  expect(harness.latest().control.keyboardVisible).toBe(false);
  expect(harness.latest().control.keys).toMatchObject({ disabled: true });
  // A tap on the disabled row belongs to the grant being stopped: refused.
  await act(async () => {
    expect(await harness.latest().control.keys?.send(41)).toBeNull();
  });
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  // Showing during Stop belongs to the grant being stopped: refused. Hiding is
  // local to the phone, so it still goes through.
  await act(async () => {
    expect(await harness.latest().control.setKeyboard(true)).toBeNull();
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledTimes(1);
  await act(async () => {
    expect(await harness.latest().control.setKeyboard(false)).toBeNull();
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledTimes(2);
  expect(harness.api.setRouteKeyboard).toHaveBeenLastCalledWith(
    "attempt-a",
    "focus-1",
    false,
    revision1,
  );

  // The Stop settles; the new display shares and the Mac approves it fresh.
  await act(async () => {
    stopped.resolve();
    await switching;
  });
  await act(async () => {
    harness.api.emit("onShareStateChanged", { ...sharingD1, displayId: "d2" });
  });
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "active", controlRevision: revision2, controlKeyboard: false }),
    ),
  );
  // A fresh approval is fresh: it neither revives the old keyboard nor keeps
  // Keys disabled from the old Stop.
  expect(harness.latest().control.keyboardVisible).toBe(false);
  expect(harness.latest().control.keys).toMatchObject({ disabled: false });

  // The actual single tap: one press sends one intent for the fresh revision,
  // and the Mac's answer mounts the keyboard again.
  await act(async () => {
    void harness.latest().control.setKeyboard(true);
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenLastCalledWith(
    "attempt-a",
    "focus-1",
    true,
    revision2,
  );
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "active", controlRevision: revision2, controlKeyboard: true }),
    ),
  );
  expect(harness.latest().control.keyboardVisible).toBe(true);
  await harness.dispose();
});

it("opens the keyboard on the Mac's text focus and closes only the one it opened", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  expect(harness.latest().control.keyboardAutoOpened).toBe(false);

  // The Mac focused editable text: one show intent for the exact grant.
  await act(async () =>
    harness.api.emit("onTextInputFocus", {
      editable: true,
      frame: { x: 120, y: 240, width: 300, height: 22 },
    }),
  );
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    true,
    controlRevisionOf(1),
  );
  expect(harness.latest().control.keyboardAutoOpened).toBe(true);
  expect(harness.latest().control.caretFrame).toEqual({ x: 120, y: 240, width: 300, height: 22 });

  // The responder mounted; focus then leaves text.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({
        controlState: "active",
        controlRevision: controlRevisionOf(1),
        controlKeyboard: true,
      }),
    ),
  );
  await act(async () => harness.api.emit("onTextInputFocus", { editable: false, frame: null }));
  expect(harness.api.setRouteKeyboard).toHaveBeenLastCalledWith(
    "attempt-a",
    "focus-1",
    false,
    controlRevisionOf(1),
  );
  expect(harness.latest().control.keyboardAutoOpened).toBe(false);
  expect(harness.latest().control.caretFrame).toBeNull();
  await harness.dispose();
});

it("keeps a keyboard the person opened through a host blur", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));

  // The person pressed Show: that keyboard is theirs, not the Mac's focus.
  await act(async () => {
    void harness.latest().control.setKeyboard(true);
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    true,
    controlRevisionOf(1),
  );
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({
        controlState: "active",
        controlRevision: controlRevisionOf(1),
        controlKeyboard: true,
      }),
    ),
  );
  await act(async () => harness.api.emit("onTextInputFocus", { editable: false, frame: null }));
  // No second intent: a manual keyboard is never closed by the host's blur.
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledTimes(1);
  expect(harness.api.dismissKeyboard).not.toHaveBeenCalled();
  await harness.dispose();
});

it("does not open the keyboard on text focus when the setting is off", async () => {
  const harness = setup({ keyboardAutomatically: false });
  await reachActiveControl(harness, controlRevisionOf(1));
  await act(async () =>
    harness.api.emit("onTextInputFocus", {
      editable: true,
      frame: { x: 10, y: 20, width: 100, height: 18 },
    }),
  );
  expect(harness.api.setRouteKeyboard).not.toHaveBeenCalled();
  expect(harness.latest().control.keyboardAutoOpened).toBe(false);
  // The manual toggle still works with the setting off.
  await act(async () => {
    void harness.latest().control.setKeyboard(true);
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    true,
    controlRevisionOf(1),
  );
  await harness.dispose();
});

it("changes nothing when the Mac never reports text focus", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  // An old Mac sends no text focus at all: only the person's toggle acts.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({
        controlState: "active",
        controlRevision: controlRevisionOf(1),
        controlKeyboard: false,
      }),
    ),
  );
  expect(harness.api.setRouteKeyboard).not.toHaveBeenCalled();
  expect(harness.api.dismissKeyboard).not.toHaveBeenCalled();
  expect(harness.latest().control.keyboardAutoOpened).toBe(false);
  await act(async () => {
    void harness.latest().control.setKeyboard(true);
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    true,
    controlRevisionOf(1),
  );
  await harness.dispose();
});

it("drops an auto-opened keyboard episode with the grant that opened it", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  await act(async () => harness.api.emit("onTextInputFocus", { editable: true, frame: null }));
  expect(harness.latest().control.keyboardAutoOpened).toBe(true);

  // Control ends: the next grant starts with no episode remembered.
  await act(async () =>
    harness.api.emit("onSourcesChanged", screenSources({ controlKeyboard: false })),
  );
  expect(harness.latest().control.phase).not.toBe("active");
  expect(harness.latest().control.keyboardAutoOpened).toBe(false);
  await harness.dispose();
});

it("hides the key row when this native build has no key path", async () => {
  const harness = setup();
  // An older bridge without the HID tap method: the row must be absent, never
  // a dead button.
  delete (harness.api as { sendRouteKey?: unknown }).sendRouteKey;
  await reachActiveControl(harness, controlRevisionOf(1));
  expect(harness.latest().control.keys).toBeNull();
  await harness.dispose();
});

it("hides paste when this native build has no text path", async () => {
  const harness = setup();
  // An older bridge without the text method: Paste is absent, never grey.
  delete (harness.api as { sendRouteText?: unknown }).sendRouteText;
  await reachActiveControl(harness, controlRevisionOf(1));
  expect(harness.latest().control.pasteText).toBeNull();
  await harness.dispose();
});

it("sends paste text through the native text path under the active grant", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const paste = harness.latest().control.pasteText;
  if (!paste) throw new Error("paste was not offered on an active grant");
  await act(async () => {
    expect(await paste("hello")).toBeNull();
  });
  expect(harness.api.sendRouteText).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    "hello",
    controlRevisionOf(1),
  );
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  await harness.dispose();
});

it("sends each key row usage through the HID key path and never asks for control", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const keys = harness.latest().control.keys;
  if (!keys) throw new Error("key row was not offered on an active grant");
  expect(keys.disabled).toBe(false);
  const usages = [41, 43, 80, 81, 82, 79, 40, 76, 74, 77, 75, 78];
  for (const usage of usages) {
    await act(async () => {
      expect(await keys.send(usage)).toBeNull();
    });
  }
  expect(harness.api.sendRouteKey.mock.calls).toEqual(
    usages.map((usage) => ["attempt-a", "focus-1", usage, 0, controlRevisionOf(1)]),
  );
  // A key tap is input only: it never asks for control or permission.
  expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
  await harness.dispose();
});

it("carries the sticky modifier bits on one key and refuses unknown usages or bits", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const keys = harness.latest().control.keys;
  if (!keys) throw new Error("key row was not offered on an active grant");
  const command = 1 << 20;
  const shift = 1 << 17;
  await act(async () => {
    expect(await keys.send(58, command | shift)).toBeNull();
  });
  // The function usage is admitted and the modifier field travels untouched.
  expect(harness.api.sendRouteKey).toHaveBeenLastCalledWith(
    "attempt-a",
    "focus-1",
    58,
    command | shift,
    controlRevisionOf(1),
  );
  // Outside the command set or the modifier mask: never bridged.
  await act(async () => {
    expect(await keys.send(4, 0)).toBeNull();
    expect(await keys.send(58, 1)).toBeNull();
    expect(await keys.send(58, -command)).toBeNull();
  });
  expect(harness.api.sendRouteKey).toHaveBeenCalledTimes(1);
  await harness.dispose();
});

it("hides the key row once the grant retires and sends nothing from the old row", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const keys = harness.latest().control.keys;
  if (!keys) throw new Error("key row was not offered on an active grant");
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
    ),
  );
  expect(harness.latest().control.keys).toBeNull();
  // The stale row's press is fenced by the presentation check at delivery.
  await act(async () => {
    expect(await keys.send(41)).toBeNull();
  });
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  await harness.dispose();
});

it("disables the key row while another action is in flight", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const keys = harness.latest().control.keys;
  if (!keys) throw new Error("key row was not offered on an active grant");
  const hold = deferred<void>();
  harness.api.gates.shareScreen = hold;
  let pending: Promise<unknown> | undefined;
  await act(async () => {
    pending = harness.latest().shareRoute({ target: "screen", displayId: "d2" });
    await Promise.resolve();
  });
  expect(harness.latest().control.keys).toMatchObject({ disabled: true });
  await act(async () => {
    await harness.latest().control.keys?.send(41);
  });
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  await act(async () => {
    hold.resolve();
    await pending;
  });
  await harness.dispose();
});

it("keeps the first pending input-mode answer when a second select lands in the same tick", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const inputMode = harness.latest().control.inputMode;
  if (!inputMode) throw new Error("input mode was not offered");
  await act(async () => {
    // Both presses read the same render: the second must be a no-op, not a new op.
    void inputMode.select("touchpad");
    void inputMode.select("touchpad");
  });
  expect(harness.api.setRouteInputMode).toHaveBeenCalledExactlyOnceWith(
    "attempt-a",
    "focus-1",
    "touchpad",
    controlRevisionOf(1),
  );
  expect(harness.latest().control.inputMode).toMatchObject({
    mode: "directTouch",
    pending: true,
    canSelect: false,
  });
  await act(async () => {
    harness.api.inputModeCalls[0]!.resolve({
      mode: "touchpad",
      requested: "touchpad",
      available: ["directTouch", "touchpad"],
    });
  });
  // The answer to the first call still applies: the refused second call
  // neither replaced it nor invalidated it.
  expect(harness.latest().control.inputMode).toMatchObject({
    mode: "touchpad",
    pending: false,
    canSelect: true,
  });
  await harness.dispose();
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

const sharingDesk: ShareState = {
  phase: "sharing",
  target: "screen",
  displayId: "d1",
  picture: { width: 1920, height: 1080 },
};

it("keeps one authorized session across a 1, 5 and 15 s foreground interruption", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    harness.api.flags.foreground = true;
    await harness.ready();
    await harness.render();
    await resolveSnapshot({ api: harness.api });
    harness.api.live.connection = connectedA;

    let shareResult: unknown;
    await act(async () => {
      void harness
        .latest()
        .shareRoute({ target: "screen", displayId: "d1" }, "Desk")
        .then((result) => {
          shareResult = result;
        });
    });
    await act(async () => {
      harness.api.gates.shareScreen.resolve();
      harness.api.emit("onShareStateChanged", sharingDesk);
    });
    expect(shareResult).toEqual({ ok: true });
    expect(harness.latest().shownScreen?.id).toBe("d1");
    expect(harness.api.focus.starts).toBe(1);

    for (const ms of [1_000, 5_000, 15_000]) {
      harness.api.flags.active = false;
      await harness.rerender();
      await act(async () => {
        vi.advanceTimersByTime(ms);
      });
      // Nothing ends the session while the app is only interrupted: the
      // attempt, its focus, the display and the shared picture all survive.
      expect(harness.api.attemptCalls).toEqual([]);
      expect(harness.api.focus.ends).toEqual([]);
      expect(harness.api.calls).toEqual(["connect", "shareScreen"]);
      expect(harness.latest().connection).toEqual(connectedA);
      expect(harness.latest().shownScreen?.id).toBe("d1");
      harness.api.flags.active = true;
      await harness.rerender();
    }

    // Back after each leave: still the ONE session, never a second socket.
    expect(harness.api.prepareHomeRoute).toHaveBeenCalledOnce();
    expect(harness.api.calls.filter((call) => call === "connect")).toHaveLength(1);
    expect(harness.api.focus.starts).toBe(1);
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("ends the preserved session when the host revokes it inside the interval", async () => {
  const harness = setup();
  harness.api.flags.foreground = true;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  harness.api.flags.active = false;
  await harness.rerender();
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "closed",
      macId: MAC_A,
      reason: "removed",
    } satisfies ConnectionState),
  );
  // The route still observes the native end while it is interrupted.
  expect(harness.latest().connection?.phase).toBe("closed");

  harness.api.flags.active = true;
  await harness.rerender();
  // A return never revives a revoked session or opens a second one.
  expect(harness.latest().connection?.phase).toBe("closed");
  expect(harness.api.prepareHomeRoute).toHaveBeenCalledOnce();
  expect(harness.api.calls.filter((call) => call === "connect")).toHaveLength(1);
  await harness.dispose();
});

it("still retires on a real background, exactly as before", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  harness.api.flags.active = false;
  harness.api.flags.foreground = false;
  await harness.rerender();
  expect(harness.api.attemptCalls).toEqual(["release:attempt-a"]);
  expect(harness.latest().connection).toBeNull();
  await harness.dispose();
});

it("keeps the one session across a Fold posture change", async () => {
  const harness = setup({ posture: true });
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  await harness.fold({ orientation: "horizontal", x: 0, y: 420, width: 800, height: 24 });
  await harness.fold({ orientation: "vertical", x: 300, y: 0, width: 24, height: 1200 });
  await harness.fold(null);

  // Posture is layout state: it never releases the attempt or its focus.
  expect(harness.api.attemptCalls).toEqual([]);
  expect(harness.api.focus.ends).toEqual([]);
  expect(harness.latest().connection).toEqual(connectedA);
  expect(harness.api.calls).toEqual(["connect"]);
  await harness.dispose();
});

it("keeps the audio row and the microphone when the Mac cannot give sound", async () => {
  const harness = setup();
  try {
    await harness.ready();
    await harness.render();
    await resolveSnapshot({ api: harness.api });
    harness.api.live.connection = connectedA;
    await act(async () => {
      void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
    });
    const revision = controlRevisionOf(9);
    await act(async () => {
      harness.api.emit("onShareStateChanged", sharingD1);
      harness.api.gates.shareScreen.resolve();
    });
    const live = {
      ...screenSources({ controlState: "active" as const, controlRevision: revision }),
      screen: {
        ...screenSources({ controlState: "active" as const, controlRevision: revision }).screen,
        mirrorAudio: {
          revision: "audio-revision-1",
          sound: "unavailable" as const,
          mic: "off" as const,
        },
      },
    };
    await act(async () => harness.api.emit("onSourcesChanged", live));

    // The row survives: sound says it cannot work, the microphone stays offered.
    expect(harness.latest().sources.screen.mirrorAudio).toEqual({
      revision: "audio-revision-1",
      sound: "unavailable",
      mic: "off",
    });
    expect(await harness.latest().setMirrorAudio("sound", true)).toBeNull();
    expect(harness.api.setMirrorAudio).not.toHaveBeenCalled();
    await act(async () => {
      await harness.latest().setMirrorAudio("mic", true);
    });
    expect(harness.api.setMirrorAudio).toHaveBeenCalledExactlyOnceWith(
      "attempt-a",
      "focus-1",
      "audio-revision-1",
      "mic",
      true,
    );
  } finally {
    await harness.dispose();
  }
});

it("explains a locked or borrowed Mac instead of naming the state", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  await act(async () =>
    harness.api.emit("onSourcesChanged", { ...emptySources, unavailable: "macLocked" }),
  );
  expect(harness.latest().unavailableNotice).toBe(
    "Mac is locked. Unlock it on the Mac, then try again.",
  );

  await act(async () =>
    harness.api.emit("onSourcesChanged", { ...emptySources, unavailable: "otherUserOnScreen" }),
  );
  expect(harness.latest().unavailableNotice).toBe(
    "Another user is on screen. Try again when the Mac is free.",
  );

  await act(async () => harness.api.emit("onSourcesChanged", emptySources));
  expect(harness.latest().unavailableNotice).toBeNull();
  await harness.dispose();
});

/**
 * The teardown ledger for one session lifetime: native listeners still
 * registered, the route-inactive subscription, the route focus and the
 * attempt. Every field must return to its empty value on unmount, whether the
 * session was live or still waiting on its first native snapshot.
 */
function expectReleased(api: ReturnType<typeof makeApi>) {
  expect(api.listenerCount()).toBe(0);
  expect(api.listenerStats.removed).toBe(api.listenerStats.added);
  expect(api.routeInactiveActive()).toBe(false);
  expect(api.focus.current).toBeUndefined();
  expect(api.focus.starts).toBe(api.focus.ends.length);
  expect(api.currentAttempt()).toBeNull();
}

it("releases every listener, subscription, focus and attempt across twenty session lifetimes", async () => {
  vi.useFakeTimers();
  try {
    // Even cycles retire a live share; odd cycles retire while the native
    // snapshot getters are still pending, so the late answers must not
    // re-register anything either.
    for (let cycle = 0; cycle < 20; cycle++) {
      const harness = setup();
      await harness.ready();
      await harness.render();
      if (cycle % 2 === 0) {
        await resolveSnapshot({ api: harness.api });
        harness.api.live.connection = connectedA;
        await act(async () => {
          void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
        });
        // The Mac establishes the presentation before the request resolves:
        // teardown below retires a live share, not just a pending focus.
        await act(async () => {
          harness.api.emit("onShareStateChanged", sharingD1);
          harness.api.gates.shareScreen.resolve();
        });
        expect(harness.latest().share).toEqual(sharingD1);
        expect(harness.api.focus.starts).toBe(1);
        // Every fourth lifetime also sees the native close before the route
        // goes: the close retires the share and consent, the unmount releases
        // the rest.
        if (cycle % 4 === 0) {
          await act(async () => harness.api.emit("onConnectionStateChanged", closedA));
        }
      }
      await harness.dispose();
      if (cycle % 2 !== 0) {
        await act(async () => {
          harness.api.snapshot.connection.resolve({ phase: "idle" });
          harness.api.snapshot.sources.resolve(emptySources);
          harness.api.snapshot.share.resolve({ phase: "none" } as ShareState);
        });
      }
      expectReleased(harness.api);
      expect(vi.getTimerCount()).toBe(0);
      // A retired session's events reach nothing: its listeners are gone.
      const calls = [...harness.api.calls];
      harness.api.emit("onConnectionStateChanged", connectedA);
      harness.api.emit("onShareStateChanged", {
        phase: "starting",
        target: "screen",
      } as ShareState);
      expect(harness.api.calls).toEqual(calls);
    }
  } finally {
    vi.useRealTimers();
  }
});

it("retires control when an equal-sized display switch carries a distinct display id", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  const first: ShareState = {
    phase: "sharing",
    target: "screen",
    displayId: "d1",
    picture: { width: 1920, height: 1080 },
  };
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
  });
  await act(async () => {
    harness.api.emit("onShareStateChanged", first);
    harness.api.gates.shareScreen.resolve();
  });
  const revision = controlRevisionOf(7);
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "active", controlRevision: revision, controlKeyboard: false }),
    ),
  );
  expect(harness.latest().control.phase).toBe("active");

  // Same picture size, other display: distinct share keys must run the
  // replacement path (consent retired), not reconcile the old presentation.
  await act(async () => {
    harness.api.emit("onShareStateChanged", { ...first, displayId: "d2" });
  });
  expect(harness.latest().share).toEqual({ ...first, displayId: "d2" });
  expect(harness.latest().control.phase).not.toBe("active");
  expect(harness.latest().sources.screen.controlState).toBeUndefined();
  await harness.dispose();
});

const windowPickerSources: Sources = {
  screen: { offered: true, canControl: false, displays: [] },
  window: { offered: false, devicePicker: true },
};

async function openWindowChooser(harness: ReturnType<typeof setup>) {
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
}

it("returns to the live Full Screen share when the window list is cancelled", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;
  await act(async () =>
    api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: controlRevisionOf(1) }),
    ),
  );

  // A live Full Screen picture.
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
  });
  await act(async () => {
    api.emit("onShareStateChanged", sharingD1);
    api.gates.shareScreen.resolve();
  });
  expect(harness.latest().share).toEqual(sharingD1);

  // Share an App Window from Full Screen stays available and reopens the
  // route instead of refusing the switch.
  expect(harness.latest().canRequestWindow).toBe(true);
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
  expect(harness.latest().restarting).toBe(true);
  await act(async () => api.gates.stopSharing.resolve());
  api.planNextAttempt("attempt-b");
  await act(async () => api.gates.disconnect.resolve());
  api.live.connection = { ...connectedA, owner: "attempt-b" };
  await act(async () =>
    api.emit("onConnectionStateChanged", { ...connectedA, owner: "attempt-b" }),
  );
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  // The fresh route asks for a window; native holds that request open.
  expect(api.windowRequests.length).toBeGreaterThan(0);
  expect(harness.latest().pendingWindow).not.toBeNull();

  // Cancel: the remembered Full Screen is shared again, never stranded on
  // the dead window list.
  const screenCalls = api.calls.filter((call) => call === "shareScreen").length;
  api.planNextAttempt("attempt-c");
  await act(async () => harness.latest().cancelWindow());
  await act(async () => api.gates.stopSharing.resolve());
  await act(async () => api.gates.disconnect.resolve());
  api.live.connection = { ...connectedA, owner: "attempt-c" };
  await act(async () =>
    api.emit("onConnectionStateChanged", { ...connectedA, owner: "attempt-c" }),
  );
  expect(api.calls.filter((call) => call === "shareScreen").length).toBe(screenCalls + 1);
  await harness.dispose();
});

it("shares Full Screen from a window list with no remembered display", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api });
  await openWindowChooser(harness);
  expect(harness.latest().pendingWindow).not.toBeNull();

  // The empty-state CTA asks for a real Full Screen share, not a bare cancel.
  await act(async () => harness.latest().shareFullScreen());
  api.planNextAttempt("attempt-b");
  await act(async () => api.gates.stopSharing.resolve());
  api.live.connection = { ...connectedA, owner: "attempt-b" };
  await act(async () => api.gates.disconnect.resolve());
  await act(async () =>
    api.emit("onConnectionStateChanged", { ...connectedA, owner: "attempt-b" }),
  );
  await act(async () => api.emit("onSourcesChanged", screenSources({})));
  expect(api.calls.filter((call) => call === "shareScreen")).toHaveLength(1);
  await harness.dispose();
});

it("forgets a pending Full Screen return when the route retires", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;
  await act(async () =>
    api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: controlRevisionOf(1) }),
    ),
  );
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
  });
  await act(async () => {
    api.emit("onShareStateChanged", sharingD1);
    api.gates.shareScreen.resolve();
  });

  // The switch remembers the Full Screen...
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
  expect(harness.latest().restarting).toBe(true);
  // ...but a route that retires owns no return into the next session.
  await act(async () => api.blur());
  await act(async () => api.gates.stopSharing.resolve());
  api.planNextAttempt("attempt-b");
  await act(async () => api.gates.disconnect.resolve());
  api.live.connection = { ...connectedA, owner: "attempt-b" };
  await act(async () =>
    api.emit("onConnectionStateChanged", { ...connectedA, owner: "attempt-b" }),
  );
  await act(async () => api.emit("onSourcesChanged", screenSources({})));
  expect(api.calls.filter((call) => call === "shareScreen")).toHaveLength(1);
  await harness.dispose();
});

it("refreshes a window list once, only after the old owner released its link", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api });
  api.autoConnect.value = true;
  await openWindowChooser(harness);
  expect(api.calls).toEqual(["connect", "shareMacWindow"]);
  expect(harness.latest().pendingWindow).not.toBeNull();

  // A double tap is one retry: the second press joins the first.
  await act(async () => {
    void harness.latest().restartWindow();
    void harness.latest().restartWindow();
  });
  expect(harness.latest().restarting).toBe(true);
  expect(api.attemptCalls).toEqual(["stopSharing:attempt-a"]);
  expect(api.calls.filter((call) => call === "connect")).toHaveLength(1);
  expect(api.calls.filter((call) => call === "shareMacWindow")).toHaveLength(1);

  // No reconnect and no second request while the old owner still holds the link.
  await act(async () => api.gates.stopSharing.resolve());
  expect(api.attemptCalls).toEqual(["stopSharing:attempt-a", "disconnect:attempt-a"]);
  expect(api.calls.filter((call) => call === "connect")).toHaveLength(1);
  expect(api.calls.filter((call) => call === "shareMacWindow")).toHaveLength(1);

  api.planNextAttempt("attempt-b");
  await act(async () => api.gates.disconnect.resolve());
  // The fresh attempt connected; the old owner's late events are fenced.
  harness.api.live.connection = { ...connectedA, owner: "attempt-b" };
  expect(api.calls.filter((call) => call === "connect")).toHaveLength(2);
  await act(async () =>
    api.emit("onShareStateChanged", {
      phase: "ended",
      reason: "stopped",
      endedOwner: "attempt-a",
    } as ShareState),
  );
  await act(async () => api.emit("onConnectionStateChanged", connectedA));
  expect(harness.latest().share).toBeNull();
  const connection = harness.latest().connection;
  expect(connection?.phase === "connected" ? connection.owner : undefined).toBe("attempt-b");

  // The fresh offer asks again exactly once, under the new owner.
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  expect(api.calls.filter((call) => call === "connect")).toHaveLength(2);
  expect(api.calls.filter((call) => call === "shareMacWindow")).toHaveLength(2);
  expect(api.windowRequests.map((request) => request.owner)).toEqual(["attempt-a", "attempt-b"]);
  expect(harness.latest().pendingWindow?.owner).toBe("attempt-b");
  expect(harness.latest().windowRestart).toBeNull();
  await harness.dispose();
});

it("ends a restart cleanly when the route leaves before the old link is released", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api });
  await openWindowChooser(harness);

  await act(async () => {
    void harness.latest().restartWindow();
  });
  expect(harness.latest().restarting).toBe(true);
  // Leaving the route retires the attempt and the retry with it.
  api.flags.active = false;
  await harness.rerender();
  expect(harness.latest().windowRestart).toBeNull();
  const callsBefore = [...api.calls];
  await act(async () => {
    api.gates.stopSharing.resolve();
    api.gates.disconnect.resolve();
  });
  // No late continuation reconnects or asks.
  expect(api.calls).toEqual(callsBefore);
  expect(api.calls).not.toContain("reconnect");
  await harness.dispose();
});

it("says the Mac's refusal once instead of looping the window request", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api });
  api.autoConnect.value = true;
  await openWindowChooser(harness);

  await act(async () => {
    void harness.latest().restartWindow();
  });
  api.planNextAttempt("attempt-b");
  await act(async () => {
    api.gates.stopSharing.resolve();
    api.gates.disconnect.resolve();
  });
  harness.api.live.connection = { ...connectedA, owner: "attempt-b" };
  // A locked Mac is a definitive refusal: no window picker came with it.
  await act(async () =>
    api.emit("onSourcesChanged", {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
      unavailable: "macLocked",
    } as Sources),
  );
  expect(harness.latest().windowRestart).toEqual({
    phase: "failed",
    message: "Mac is locked. Unlock it on the Mac, then try again.",
  });
  // Nothing retried by itself.
  expect(api.calls.filter((call) => call === "shareMacWindow")).toHaveLength(1);
  expect(api.prepareHomeRoute).toHaveBeenCalledTimes(2);
  await harness.dispose();
});

it("keeps a manual Try again after a window request times out", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api });
  await openWindowChooser(harness);
  expect(harness.latest().windowDeadEnd).toBe(false);
  await act(async () => api.gates.windowShare.reject({ code: "timeout" }));
  expect(harness.latest().windowDeadEnd).toBe(true);
  expect(harness.latest().pendingWindow).toBeNull();
  // One dead end, no self-restart.
  expect(api.calls.filter((call) => call === "shareMacWindow")).toHaveLength(1);
  await harness.dispose();
});

it("asks only the newest offer when a publication replaces a scheduled ask", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    // A just-lost grant schedules the next ask instead of asking at once.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
      ),
    );
    expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
    // The Mac replaces the offer before the timer fires: the old ask is
    // dropped and only the newest offer is asked.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(3) }),
      ),
    );
    await act(async () => {
      vi.advanceTimersByTime(1_000);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledExactlyOnceWith(
      "attempt-a",
      "focus-1",
      controlRevisionOf(3),
    );
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("waits for an explicit display switch to reach its display before asking", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    await reachActiveControl(harness, controlRevisionOf(1));
    // A just-lost grant leaves a scheduled ask for the old display.
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
      ),
    );
    await act(async () => {
      await harness.latest().selectDisplay("d2", "Desk", () => true);
    });
    await act(async () => {
      vi.advanceTimersByTime(5_000);
    });
    expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
    // The target display arrives: the switch's own ask goes out exactly once.
    await act(async () => {
      harness.api.emit("onShareStateChanged", { ...sharingD1, displayId: "d2" });
      harness.api.emit(
        "onSourcesChanged",
        screenSources({
          controlState: "available",
          controlRevision: controlRevisionOf(3),
          currentDisplayId: "d2",
        }),
      );
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledExactlyOnceWith(
      "attempt-a",
      "focus-1",
      controlRevisionOf(3),
    );
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("sends nothing from a stale row after the app goes to the background", async () => {
  const harness = setup();
  // An interruption keeps the route; only interactivity drops.
  harness.api.flags.foreground = true;
  await reachActiveControl(harness, controlRevisionOf(1));
  const keys = harness.latest().control.keys;
  if (!keys) throw new Error("key row was not offered on an active grant");
  harness.api.flags.active = false;
  await harness.rerender();
  await act(async () => {
    expect(await keys.send(41)).toBeNull();
  });
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  await harness.dispose();
});

it("never races a stop in flight with an automatic ask", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  // Hold the native Stop so an automatic ask could race it.
  const stopped = deferred<void>();
  harness.api.stopRouteControl.mockImplementationOnce(async () => {
    await stopped.promise;
  });
  await act(async () => {
    void harness.latest().selectDisplay("d2", "Desk", () => true);
    await Promise.resolve();
  });
  expect(harness.api.stopRouteControl).toHaveBeenCalledTimes(1);
  // The Mac offers control again while Stop is still in flight: no ask.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
    ),
  );
  expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
  // The stop settles: the switch owns the surface, so still no ask for the
  // offer it replaced.
  await act(async () => {
    stopped.resolve();
    await Promise.resolve();
  });
  expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
  await harness.dispose();
});

it("never asks by itself while the app is backgrounded, and resumes its wait", async () => {
  vi.useFakeTimers();
  try {
    const harness = setup();
    // A foreground interruption keeps the session; only interactivity drops.
    harness.api.flags.foreground = true;
    await reachActiveControl(harness, controlRevisionOf(1));
    await act(async () =>
      harness.api.emit(
        "onSourcesChanged",
        screenSources({ controlState: "available", controlRevision: controlRevisionOf(2) }),
      ),
    );
    expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
    // An interruption keeps the route but drops interactivity: the timer dies.
    harness.api.flags.active = false;
    await harness.rerender();
    await act(async () => {
      vi.advanceTimersByTime(5_000);
    });
    expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
    // Back: the same offer is asked after its remaining backoff, once.
    harness.api.flags.active = true;
    await harness.rerender();
    await act(async () => {
      vi.advanceTimersByTime(1_000);
    });
    expect(harness.api.requestRouteControl).toHaveBeenCalledExactlyOnceWith(
      "attempt-a",
      "focus-1",
      controlRevisionOf(2),
    );
    await harness.dispose();
  } finally {
    vi.useRealTimers();
  }
});

it("keeps one keyboard call in flight", async () => {
  const harness = setup();
  await reachActiveControl(harness, controlRevisionOf(1));
  const held = deferred<void>();
  harness.api.setRouteKeyboard.mockImplementationOnce(async () => {
    await held.promise;
  });
  const show = harness.latest().control.setKeyboard;
  await act(async () => {
    // Both presses read the same render; only the first may reach native.
    void show(true);
    void show(true);
  });
  expect(harness.api.setRouteKeyboard).toHaveBeenCalledTimes(1);
  await act(async () => held.resolve());
  await harness.dispose();
});

it("keeps one quality change and drops an answer that outlived its connection", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  const answers: Array<{ resolve: (value: unknown) => void; reject: (error: unknown) => void }> =
    [];
  const changeQuality = vi.fn(
    () =>
      new Promise((resolve, reject) => {
        answers.push({ resolve, reject });
      }),
  );
  Object.assign(harness.api, {
    getHostSettings: vi.fn(async () => ({ supported: false })),
    changeQuality,
  });

  let staleSuccess: unknown;
  let staleFailure: unknown;
  await act(async () => {
    void harness
      .latest()
      .quality.change(2000)
      .then((value) => {
        staleSuccess = value;
      });
    // A second tap is refused, not stacked.
    void harness.latest().quality.change(3000);
  });
  expect(changeQuality).toHaveBeenCalledTimes(1);
  // A reconnect retires the in-flight change: its answer settles nothing.
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "reconnecting",
      macId: MAC_A,
      attempt: 1,
    }),
  );
  // No live connected link: a new change is refused instead of bridged.
  await act(async () => {
    expect(await harness.latest().quality.change(2500)).toBeNull();
  });
  expect(changeQuality).toHaveBeenCalledTimes(1);
  await act(async () => {
    answers[0]!.resolve({
      field: "bitrate",
      requested: 2000,
      applied: true,
      settings: { supported: false },
    });
  });
  expect(staleSuccess).toBeNull();
  expect(harness.latest().quality.note).toBeNull();

  // The same fence drops a late failure too.
  await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
  await act(async () => {
    void harness
      .latest()
      .quality.change(2000)
      .then((value) => {
        staleFailure = value;
      });
  });
  expect(changeQuality).toHaveBeenCalledTimes(2);
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "closed",
      macId: MAC_A,
      reason: "networkLost",
    }),
  );
  await act(async () => answers[1]!.reject({ code: "notOffered" }));
  expect(staleFailure).toBeNull();
  expect(harness.latest().quality.note).toBeNull();
  await harness.dispose();
});

it("drops a sound answer that belongs to an older publication", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
  });
  const audio = { revision: "audio-1", sound: "off" as const, mic: "off" as const };
  await act(async () => {
    harness.api.emit("onShareStateChanged", sharingD1);
    harness.api.gates.shareScreen.resolve();
  });
  await act(async () => {
    harness.api.emit("onSourcesChanged", {
      ...screenSources({}),
      screen: { ...screenSources({}).screen, mirrorAudio: audio },
    });
  });
  expect(harness.latest().sources.screen.mirrorAudio).toEqual(audio);

  const held = deferred<void>();
  Object.assign(harness.api, {
    setMirrorAudio: vi.fn(async () => {
      await held.promise;
      throw { code: "notOffered" };
    }),
  });
  let result: string | null | undefined;
  await act(async () => {
    void harness
      .latest()
      .setMirrorAudio("sound", true)
      .then((value) => {
        result = value;
      });
  });
  // A new publication lands before the native answer: the answer is stale.
  await act(async () => {
    harness.api.emit("onSourcesChanged", {
      ...screenSources({}),
      screen: { ...screenSources({}).screen, mirrorAudio: { ...audio, revision: "audio-2" } },
    });
  });
  await act(async () => {
    held.resolve();
    await Promise.resolve();
  });
  expect(result).toBeNull();

  // One answer per call: a superseded call's failure stays silent.
  const heldTwo = deferred<void>();
  let firstOfTwo = false;
  Object.assign(harness.api, {
    setMirrorAudio: vi.fn(async () => {
      if (!firstOfTwo) {
        firstOfTwo = true;
        await heldTwo.promise;
        throw { code: "notOffered" };
      }
      return null;
    }),
  });
  let supersededAnswer: string | null | undefined;
  await act(async () => {
    void harness
      .latest()
      .setMirrorAudio("sound", false)
      .then((value) => {
        supersededAnswer = value;
      });
  });
  await act(async () => {
    await harness.latest().setMirrorAudio("sound", false);
  });
  await act(async () => {
    heldTwo.resolve();
    await Promise.resolve();
  });
  expect(supersededAnswer).toBeNull();
  await harness.dispose();
});

function windowOfferSources(offer: WindowOffer): Sources {
  return {
    screen: { offered: false, displays: [], canControl: false },
    window: { offered: false, offer },
  };
}

const readyWindowOffer: WindowOffer = {
  offerId: "offer-1",
  phase: "ready",
  catalog: "running",
  choices: [{ id: "w1", app: "Notes", title: "Note", kind: "window" }],
  page: 0,
  pageCount: 1,
};

it("reattaches the window a returning press shared instead of opening the chooser", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(1);

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.latest().windowResumeNote).toBeNull();
  await harness.dispose();
});

it("keeps a returning press resuming through a publication that is not the window list", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(1);

  // A queued screen-only publication can reach JS after the window request
  // started. It is not the Mac's answer to that request.
  await act(async () => {
    harness.api.emit("onSourcesChanged", emptySources);
    await Promise.resolve();
  });
  expect(harness.latest().windowResuming).toBe(true);
  expect(harness.latest().windowResumeNote).toBeNull();

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowResuming).toBe(false);
  await harness.dispose();
});

it("says the share ended when a returning press no longer has its window", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "gone", app: "Safari", title: "Apple" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([]);
  expect(harness.latest().windowResumeNote).toBe("The window share ended. Choose a window.");
  // A fresh pick clears the spent resume line.
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(harness.latest().windowResumeNote).toBeNull();
  await harness.dispose();
});

it("says two same-named windows are ambiguous instead of ended", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "s1", app: "Safari", title: "Apple" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));

  await act(async () => {
    harness.api.emit(
      "onSourcesChanged",
      windowOfferSources({
        ...readyWindowOffer,
        choices: [
          { id: "s1", app: "Safari", title: "Apple", kind: "window" },
          { id: "s2", app: "Safari", title: "Apple", kind: "window" },
        ],
      }),
    );
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([]);
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.latest().windowResumeNote).toBe(
    "More than one window has that name. Choose a window.",
  );
  await harness.dispose();
});

it("ends a pending resume when the Mac denies the window list", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));

  await act(async () => {
    harness.api.emit(
      "onSourcesChanged",
      windowOfferSources({ ...readyWindowOffer, phase: "denied", choices: [] }),
    );
    await Promise.resolve();
  });
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.latest().windowResumeNote).toBe("The window share ended. Choose a window.");
  await harness.dispose();
});

it("keeps a pending resume through a rotated window list and attaches the next one", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));

  await act(async () => {
    harness.api.emit(
      "onSourcesChanged",
      windowOfferSources({ ...readyWindowOffer, phase: "pending" }),
    );
    await Promise.resolve();
  });
  expect(harness.latest().windowResuming).toBe(true);
  // The offer rotates away before its replacement: that is not proof the
  // window is gone, so the wait goes on instead of claiming the share ended.
  await act(async () => {
    harness.api.emit("onSourcesChanged", windowPickerSources);
    await Promise.resolve();
  });
  expect(harness.latest().windowResuming).toBe(true);
  expect(harness.latest().windowResumeNote).toBeNull();

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowResuming).toBe(false);
  await harness.dispose();
});

it("re-asks the window list when the return's link replaces its request", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(1);

  // The return adopts a stale connected state and asks; the link is then
  // replaced, retiring that request before the Mac answered. That is not
  // proof the window is gone, so the press keeps resuming.
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "closed",
      macId: MAC_A,
      reason: "networkLost",
    }),
  );
  expect(harness.latest().windowResuming).toBe(true);
  expect(harness.latest().windowResumeNote).toBeNull();

  // The fresh link publishes its offer again: the press asks the Mac again.
  await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
  await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(2);

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowResuming).toBe(false);
  await harness.dispose();
});

it("re-arms the returned window when the replaced link drops its held share", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  // The Mac still shares the window when the app comes back. The share event
  // is only taken beside a window publication, and it satisfies the return
  // without asking.
  await act(async () =>
    harness.api.emit("onSourcesChanged", {
      screen: { offered: false, displays: [], canControl: false },
      window: { offered: true },
    }),
  );
  await act(async () =>
    harness.api.emit("onShareStateChanged", {
      phase: "sharing",
      target: "window",
      app: "Notes",
      title: "Note",
      picture: { width: 800, height: 600 },
    }),
  );
  // Taken, not dropped: the held share clears the resume for now.
  expect(harness.latest().share).toMatchObject({ phase: "sharing", target: "window" });
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.api.windowRequests).toHaveLength(0);

  // The link the return replaced drops that share. It is not an end the Mac
  // chose, so the remembered window is armed again, not consumed.
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "closed",
      macId: MAC_A,
      reason: "networkLost",
    }),
  );
  expect(harness.latest().windowResuming).toBe(true);
  await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
  await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(1);

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  await harness.dispose();
});

async function heldReturnedWindow() {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () =>
    harness.api.emit("onSourcesChanged", {
      screen: { offered: false, displays: [], canControl: false },
      window: { offered: true },
    }),
  );
  await act(async () =>
    harness.api.emit("onShareStateChanged", {
      phase: "sharing",
      target: "window",
      app: "Notes",
      title: "Note",
      picture: { width: 800, height: 600 },
    }),
  );
  expect(harness.latest().windowResuming).toBe(false);
  return { harness, memory };
}

it("re-arms a held window dropped to none once and keeps it attached", async () => {
  const { harness } = await heldReturnedWindow();
  await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
  expect(harness.latest().windowResuming).toBe(true);
  expect(harness.latest().windowResumeNote).toBeNull();
  // A repeated drop does not arm the same resume twice.
  await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
  expect(harness.latest().windowResuming).toBe(true);
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(1);

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.api.windowRequests).toHaveLength(1);
  // Attaching the window clears the held arm: a later link replacement and
  // drop must not re-arm it or ask the Mac again.
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "closed",
      macId: MAC_A,
      reason: "networkLost",
    }),
  );
  expect(harness.latest().windowResuming).toBe(false);
  await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
  await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.api.windowRequests).toHaveLength(1);
  await harness.dispose();
});

it("keeps a held window waiting while the replacement share is starting", async () => {
  const { harness } = await heldReturnedWindow();
  await act(async () =>
    harness.api.emit("onShareStateChanged", { phase: "starting", target: "window" }),
  );
  expect(harness.latest().share).toEqual({ phase: "starting", target: "window" });
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.api.windowRequests).toHaveLength(0);

  // Once that start drops, the held window is still armed and asks again.
  await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
  expect(harness.latest().windowResuming).toBe(true);
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(1);
  await harness.dispose();
});

it("leaves a real ended share alone and forgets the remembered window", async () => {
  const { harness, memory } = await heldReturnedWindow();
  await act(async () =>
    harness.api.emit("onShareStateChanged", { phase: "ended", reason: "stopped" }),
  );
  expect(harness.latest().share).toEqual({ phase: "ended", reason: "stopped" });
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.latest().windowResumeNote).toBeNull();
  expect(memory.recallWindow(MAC_A)).toBeNull();

  // A fresh link and picker publication never re-arm the ended window.
  await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
  await act(async () =>
    harness.api.emit("onConnectionStateChanged", {
      phase: "closed",
      macId: MAC_A,
      reason: "networkLost",
    }),
  );
  await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.api.windowRequests).toHaveLength(0);
  await harness.dispose();
});

it("does not spend the re-ask budget while the return's first ask is in flight", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;

  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
  expect(harness.api.windowRequests).toHaveLength(1);
  // The replaced link retires that request twice before any list arrives.
  for (const expected of [2, 3]) {
    await act(async () =>
      harness.api.emit("onConnectionStateChanged", {
        phase: "closed",
        macId: MAC_A,
        reason: "networkLost",
      }),
    );
    await act(async () => harness.api.emit("onConnectionStateChanged", connectedA));
    await act(async () => harness.api.emit("onShareStateChanged", { phase: "none" }));
    await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
    expect(harness.api.windowRequests).toHaveLength(expected);
    expect(harness.latest().windowResumeNote).toBeNull();
  }

  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowResuming).toBe(false);
  await harness.dispose();
});

it("resumes a remembered window after a manual opening, not only a window intent", async () => {
  // The person opened Mirror from the Mac row and picked a window there:
  // the return still reattaches it instead of opening the chooser in silence.
  const harness = setup({ resume: true, manualResume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));

  expect(harness.api.windowRequests).toHaveLength(1);
  await act(async () => {
    harness.api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowResuming).toBe(false);
  await harness.dispose();
});

it("remembers the chosen window only once the Mac accepts the pick", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "old", app: "Mail", title: "Inbox" });
  await harness.render();
  await resolveSnapshot({ api });
  api.live.connection = connectedA;
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
  await act(async () => api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer)));
  expect(memory.recallWindow(MAC_A)).toMatchObject({ choiceId: "old", app: "Mail" });

  // A rejected choose leaves the earlier remembered window untouched.
  api.shareChoices.push({ error: { code: "notOffered" } });
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(memory.recallWindow(MAC_A)).toMatchObject({ choiceId: "old", app: "Mail" });

  // An accepted choose replaces it with the window that was picked.
  api.shareChoices.push({});
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(memory.recallWindow(MAC_A)).toMatchObject({
    choiceId: "w1",
    app: "Notes",
    title: "Note",
  });
  memory.forgetWindow(MAC_A);
  await harness.dispose();
});

it("updates the remembered window to the fresh offer row it reattaches", async () => {
  const harness = setup({ resume: true });
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "old", app: "Safari", title: "Apple" });
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));

  await act(async () => {
    harness.api.emit(
      "onSourcesChanged",
      windowOfferSources({
        ...readyWindowOffer,
        choices: [{ id: "fresh", app: "Safari", title: "Apple", kind: "window" }],
      }),
    );
    await Promise.resolve();
  });
  expect(harness.api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "fresh" }]);
  expect(memory.recallWindow(MAC_A)).toMatchObject({
    choiceId: "fresh",
    app: "Safari",
    title: "Apple",
  });
  memory.forgetWindow(MAC_A);
  await harness.dispose();
});

it("forgets the remembered window when the person cancels the chooser", async () => {
  const harness = setup();
  await harness.ready();
  const memory = await import("./mirrorWindowMemory");
  memory.rememberWindow(MAC_A, { id: "w1", app: "Notes", title: "Note" });
  await harness.render();
  expect(memory.recallWindow(MAC_A)).not.toBeNull();

  await act(async () => {
    harness.latest().cancelWindow();
  });
  expect(memory.recallWindow(MAC_A)).toBeNull();
  await harness.dispose();
});

it("leaves a manual return with no remembered window as a fresh opening", async () => {
  const harness = setup({ resume: true, manualResume: true });
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));

  expect(harness.api.windowRequests).toEqual([]);
  expect(harness.latest().windowResuming).toBe(false);
  expect(harness.latest().windowResumeNote).toBeNull();
  await harness.dispose();
});

const manualReturnOutcomes: ReadonlyArray<{
  readonly name: string;
  readonly remembered: { readonly id: string; readonly app: string; readonly title: string };
  readonly offer: WindowOffer;
  readonly note: string;
}> = [
  {
    name: "gone from the Mac's list",
    remembered: { id: "gone", app: "Safari", title: "Apple" },
    offer: readyWindowOffer,
    note: "The window share ended. Choose a window.",
  },
  {
    name: "ambiguous by app and title",
    remembered: { id: "s1", app: "Safari", title: "Apple" },
    offer: {
      ...readyWindowOffer,
      choices: [
        { id: "s1", app: "Safari", title: "Apple", kind: "window" },
        { id: "s2", app: "Safari", title: "Apple", kind: "window" },
      ],
    },
    note: "More than one window has that name. Choose a window.",
  },
  {
    name: "refused by the Mac's window list",
    remembered: { id: "w1", app: "Notes", title: "Note" },
    offer: { ...readyWindowOffer, phase: "denied", choices: [] },
    note: "The window share ended. Choose a window.",
  },
];

it.each(manualReturnOutcomes)(
  "names the end of a manual return whose remembered window is $name",
  async ({ remembered, offer, note }) => {
    const harness = setup({ resume: true, manualResume: true });
    await harness.ready();
    const memory = await import("./mirrorWindowMemory");
    memory.rememberWindow(MAC_A, remembered);
    await harness.render();
    await resolveSnapshot({ api: harness.api });
    harness.api.live.connection = connectedA;
    await act(async () => harness.api.emit("onSourcesChanged", windowPickerSources));
    expect(harness.api.windowRequests).toHaveLength(1);

    await act(async () => {
      harness.api.emit("onSourcesChanged", windowOfferSources(offer));
      await Promise.resolve();
    });
    expect(harness.api.choiceCalls).toEqual([]);
    expect(harness.latest().windowResuming).toBe(false);
    expect(harness.latest().windowResumeNote).toBe(note);
    await harness.dispose();
  },
);

it("keeps the accepted window start when a choice is rejected and retries", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));

  let startResult: unknown;
  await act(async () => {
    void harness
      .latest()
      .shareRoute({ target: "macWindow" })
      .then((result) => {
        startResult = result;
      });
  });
  expect(api.calls).toEqual(["connect", "shareMacWindow"]);
  await act(async () => api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer)));
  const accepted = harness.latest().pendingWindow;
  expect(accepted).toMatchObject({ macId: MAC_A, owner: "attempt-a" });

  // The Mac rejects the first choice: the accepted start is not cancelled.
  api.shareChoices.push({ error: { code: "notOffered" } });
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(harness.latest().pendingWindow).toBe(accepted);
  expect(harness.latest().choosing).toBe(false);
  expect(harness.latest().error).toBe("The Mac is not offering a mirror right now.");
  expect(api.calls).not.toContain("stopSharing");
  expect(api.currentAttempt()).toBe("attempt-a");

  // A retry on the same offer succeeds and lands the picture.
  api.shareChoices.push({});
  api.live.share = {
    phase: "sharing",
    target: "window",
    app: "Notes",
    title: "Note",
    picture: { width: 400, height: 300 },
  };
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(api.choiceCalls).toEqual([
    { offerId: "offer-1", choiceId: "w1" },
    { offerId: "offer-1", choiceId: "w1" },
  ]);
  await act(async () => api.gates.windowShare.resolve());
  expect(startResult).toEqual({ ok: true });
  expect(harness.latest().pendingWindow).toBeNull();
  expect(harness.latest().share).toEqual(api.live.share);
  await harness.dispose();
});

it("still restarts a chosen window that shows no picture (Try again)", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
  await act(async () => api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer)));

  api.shareChoices.push({});
  api.live.share = {
    phase: "sharing",
    target: "window",
    app: "Notes",
    title: "Note",
    picture: { width: 400, height: 300 },
  };
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  await act(async () => api.gates.windowShare.resolve());
  expect(harness.latest().share).toEqual(api.live.share);

  // A chosen window that shows no picture is the Try again case: the retry
  // must still tear the start down and reopen the chooser. The chooser,
  // not this path, is what ignores a late Open an app answer.
  const attemptCalls = [...api.attemptCalls];
  await act(async () => {
    void harness.latest().restartWindow();
  });
  expect(harness.latest().restarting).toBe(true);
  expect(api.attemptCalls).toEqual([...attemptCalls, "stopSharing:attempt-a"]);
  await act(async () => api.gates.stopSharing.resolve());
  await act(async () => api.gates.disconnect.resolve());
  await harness.dispose();
});

it("names the chosen window until its picture arrives", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
  await act(async () => api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer)));
  api.shareChoices.push({});
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(harness.latest().windowWait).toMatchObject({ app: "Notes", reason: null });

  // A bare `none` neither retires the window state nor the wait: the native
  // start they belong to is still pending behind it.
  await act(async () => api.emit("onShareStateChanged", { phase: "none" }));
  expect(harness.latest().share).toEqual({ phase: "starting", target: "window" });
  expect(harness.latest().windowWait).not.toBeNull();

  // The Mac's own reason reaches the wait and outranks its age.
  const offer = windowOfferSources(readyWindowOffer);
  await act(async () =>
    api.emit("onSourcesChanged", {
      ...offer,
      window: { ...offer.window, wait: "minimized" },
    }),
  );
  expect(harness.latest().windowWait).toMatchObject({ app: "Notes", reason: "minimized" });

  // The first frame ends it, and a later frame never re-shows it.
  api.live.share = {
    phase: "sharing",
    target: "window",
    app: "Notes",
    title: "Note",
    picture: { width: 400, height: 300 },
  };
  await act(async () => api.gates.windowShare.resolve());
  expect(harness.latest().windowWait).toBeNull();
  await act(async () => api.emit("onShareStateChanged", api.live.share));
  expect(harness.latest().windowWait).toBeNull();
  await harness.dispose();
});

it("retries the window it waited on instead of reopening the list", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.autoConnect.value = true;
  api.live.connection = connectedA;
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
  await act(async () => api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer)));
  api.shareChoices.push({});
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(harness.latest().windowWait).toMatchObject({ app: "Notes" });

  // Try again tears the stalled start down, reconnects and reattaches.
  await act(async () => {
    harness.latest().retryWindow();
  });
  expect(harness.latest().restarting).toBe(true);
  api.planNextAttempt("attempt-b");
  await act(async () => {
    api.gates.stopSharing.resolve();
    api.gates.disconnect.resolve();
  });
  harness.api.live.connection = { ...connectedA, owner: "attempt-b" };
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  expect(api.windowRequests).toHaveLength(2);
  api.shareChoices.push({});
  await act(async () => {
    api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(api.choiceCalls).toEqual([
    { offerId: "offer-1", choiceId: "w1" },
    { offerId: "offer-1", choiceId: "w1" },
  ]);
  expect(harness.latest().windowWait).toMatchObject({ app: "Notes" });
  await harness.dispose();
});

it("chooses another window by reopening the list without reattaching", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.autoConnect.value = true;
  api.live.connection = connectedA;
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  await act(async () => {
    void harness.latest().shareRoute({ target: "macWindow" });
  });
  await act(async () => api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer)));
  api.shareChoices.push({});
  await act(async () => {
    await harness.latest().chooseWindow("w1");
  });
  expect(harness.latest().windowWait).toMatchObject({ app: "Notes" });

  // Choose another window tears the stalled start down and clears its line.
  await act(async () => {
    harness.latest().chooseAnotherWindow();
  });
  expect(harness.latest().windowWait).toBeNull();
  expect(harness.latest().restarting).toBe(true);

  api.planNextAttempt("attempt-b");
  await act(async () => {
    api.gates.stopSharing.resolve();
    api.gates.disconnect.resolve();
  });
  harness.api.live.connection = { ...connectedA, owner: "attempt-b" };
  await act(async () => api.emit("onSourcesChanged", windowPickerSources));
  expect(api.windowRequests).toHaveLength(2);
  expect(harness.latest().windowResuming).toBe(false);

  // The fresh offer waits for a pick instead of reattaching Notes.
  await act(async () => {
    api.emit("onSourcesChanged", windowOfferSources(readyWindowOffer));
    await Promise.resolve();
  });
  expect(api.choiceCalls).toEqual([{ offerId: "offer-1", choiceId: "w1" }]);
  expect(harness.latest().windowWait).toBeNull();
  expect(harness.latest().windowResumeNote).toBeNull();
  expect(harness.latest().pendingWindow).not.toBeNull();
  await harness.dispose();
});

it.each(["share read first", "teardown read first"] as const)(
  "fences a pending share in both ownership read orders: %s",
  async (order) => {
    const harness = setup();
    const { api } = harness;
    await harness.ready();
    await harness.render();
    await resolveSnapshot({ api: harness.api });
    api.live.connection = connectedA;
    const shareRead = deferred<ConnectionState>();
    const teardownRead = deferred<ConnectionState>();
    api.live.reads.push(shareRead, teardownRead);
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
    await act(async () => {
      if (order === "share read first") {
        shareRead.resolve(connectedA);
        teardownRead.resolve(connectedA);
      } else {
        teardownRead.resolve(connectedA);
        shareRead.resolve(connectedA);
      }
    });
    // Whichever ownership read resumes first, the taken slot fences the share.
    expect(api.calls).not.toContain("shareScreen");
    await act(async () => {
      api.gates.stopSharing.resolve();
      api.gates.disconnect.resolve();
    });
    expect(stopResult).toBeNull();
    expect(shareResult).toBeNull();
    expect(api.calls).toEqual(["connect", "stopSharing", "disconnect"]);
    await harness.dispose();
  },
);

it("joins a same-owner concurrent teardown into one native stop and disconnect", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;
  let first!: Promise<string | null>;
  let second!: Promise<string | null>;
  await act(async () => {
    first = harness.latest().stopAndDisconnect();
    second = harness.latest().stopAndDisconnect();
  });
  expect(second).toBe(first);
  expect(api.calls).toEqual(["connect", "stopSharing"]);
  await act(async () => api.gates.stopSharing.resolve());
  expect(api.calls).toEqual(["connect", "stopSharing", "disconnect"]);
  await act(async () => api.gates.disconnect.resolve());
  expect(await first).toBeNull();
  expect(await second).toBeNull();
  await harness.dispose();
});

it("never reuses a switch label for a replaced picture", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;

  // First accepted picture on d1.
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" }, "Studio");
  });
  await act(async () => {
    api.emit("onShareStateChanged", {
      phase: "sharing",
      target: "screen",
      displayId: "d1",
      picture: { width: 900, height: 600 },
    } satisfies ShareState);
    api.gates.shareScreen.resolve();
  });
  expect(harness.latest().shownScreen?.id).toBe("d1");

  // A switch toward d2 is pending: its label describes the d1 picture.
  const switchGate = deferred<void>();
  api.shareGates.push(switchGate);
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d2" }, "Desk");
  });
  expect(harness.latest().switchingTo).toBe("Desk");

  // The picture is replaced before that dispatch answers: the old label no
  // longer describes the picture the picker marks as shown.
  await act(async () => {
    api.emit("onShareStateChanged", {
      phase: "sharing",
      target: "screen",
      displayId: "d2",
      picture: { width: 1920, height: 1080 },
    } satisfies ShareState);
  });
  expect(harness.latest().shownScreen).toBeNull();
  expect(harness.latest().switchingTo).toBeNull();

  // Settling the replaced switch confirms d2; a new switch gets its own label.
  await act(async () => switchGate.resolve());
  expect(harness.latest().shownScreen?.id).toBe("d2");
  const nextGate = deferred<void>();
  api.shareGates.push(nextGate);
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" }, "Studio");
  });
  expect(harness.latest().switchingTo).toBe("Studio");
  await act(async () => nextGate.resolve());
  await harness.dispose();
});

it("does not re-admit a picture after a teardown took the surface", async () => {
  const harness = setup();
  const { api } = harness;
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  api.live.connection = connectedA;

  const shareGate = deferred<void>();
  api.shareGates.push(shareGate);
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" }, "Desk");
  });
  // Native reports the picture while the start is still settling.
  await act(async () => {
    api.emit("onShareStateChanged", {
      phase: "sharing",
      target: "screen",
      displayId: "d1",
      picture: { width: 900, height: 600 },
    } satisfies ShareState);
  });
  // The user leaves: the teardown owns the surface before the start answers.
  await act(async () => {
    void harness.latest().stopAndDisconnect();
  });
  await act(async () => shareGate.resolve());
  expect(harness.latest().shownScreen).toBeNull();
  await act(async () => {
    api.gates.stopSharing.resolve();
    api.gates.disconnect.resolve();
  });
  await harness.dispose();
});
