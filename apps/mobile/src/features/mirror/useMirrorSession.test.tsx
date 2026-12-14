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
    holdConnect: { value: boolean };
    live: {
      connection: ConnectionState | null;
      share: ShareState | null;
      reads: Deferred<ConnectionState>[];
    };
    shareGates: Deferred<void>[];
    shareChoices: Array<{ gate?: Deferred<void>; error?: unknown }>;
    choiceCalls: Array<{ offerId: string; choiceId: string }>;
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
    stopSharing: deferred<void>(),
    disconnect: deferred<void>(),
  };
  let connectionCalls = 0;
  let focusSequence = 0;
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
    subscribeToRouteInactive: (retire: () => void) => {
      onRouteInactive = retire;
      return () => {
        onRouteInactive = undefined;
      };
    },
    blur: () => onRouteInactive?.(),
    shareRoute: async (
      owner: string,
      focusId: string,
      selection?: { target?: string; offerId?: string; choiceId?: string },
    ) => {
      if (owner !== currentAttempt) throw { code: "superseded" };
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
    stopRouteControl: vi.fn(async (_owner: string, _focus: string, _revision: string) => {}),
    setRouteKeyboard: vi.fn(
      async (_owner: string, _focus: string, _visible: boolean, _revision: string) => {},
    ),
    setRouteInputMode: vi.fn(
      (owner: string, focus: string, mode: string, revision: string) =>
        new Promise<MirrorInputModeSnapshot>((resolve, reject) => {
          inputModeCalls.push({ args: [owner, focus, mode, revision], resolve, reject });
        }),
    ),
    inputModeCalls,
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
    getShareState: () =>
      live.share === null ? snapshot.share.promise : Promise.resolve(live.share),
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
    focus,
    rejectShare,
    live,
    shareGates,
    shareChoices,
    choiceCalls,
    snapshot,
    gates,
  };
  mocks.api = api;
  return api;
}

function setup(options: { posture?: boolean } = {}) {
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
      undefined,
      // Undefined keeps the hook's own default (foreground follows active).
      api.flags.foreground,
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
    siblings: [],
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

it("asks for control once per explicit open or switch and never again on its own", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot({ api: harness.api });
  harness.api.live.connection = connectedA;
  const revision1 = controlRevisionOf(1);
  const revision2 = controlRevisionOf(2);
  const revision3 = controlRevisionOf(3);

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

  // Host Stop republishes available with a new revision: no automatic re-ask.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: revision2 }),
    ),
  );
  expect(harness.latest().control.phase).toBe("available");
  expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);

  // An explicit display switch arms one fresh start for the new display.
  await act(async () => {
    await harness.latest().selectDisplay("d2", "Desk", () => true);
  });
  await act(async () => {
    harness.api.emit("onShareStateChanged", { ...sharingD1, displayId: "d2" });
    harness.api.emit(
      "onSourcesChanged",
      screenSources({
        controlState: "available",
        controlRevision: revision3,
        currentDisplayId: "d2",
      }),
    );
  });
  expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(2);
  expect(harness.api.requestRouteControl).toHaveBeenLastCalledWith(
    "attempt-a",
    "focus-1",
    revision3,
  );

  // The public snapshot no longer exposes any request or stop affordance.
  const control = harness.latest().control as unknown as Record<string, unknown>;
  for (const removed of ["request", "canRequest", "stop", "canStop"]) {
    expect(control).not.toHaveProperty(removed);
  }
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
      willRetry: false,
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

const windowPickerSources: Sources = {
  screen: { offered: false, displays: [], canControl: false },
  window: { offered: false, devicePicker: true },
  siblings: [],
};

function windowOfferSources(offer: WindowOffer): Sources {
  return {
    screen: { offered: false, displays: [], canControl: false },
    window: { offered: false, offer },
    siblings: [],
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
  expect(api.calls).toEqual(["connect", "shareScreen"]);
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
  await act(async () => api.gates.shareScreen.resolve());
  expect(startResult).toEqual({ ok: true });
  expect(harness.latest().pendingWindow).toBeNull();
  expect(harness.latest().share).toEqual(api.live.share);
  await harness.dispose();
});

for (const order of ["share read first", "teardown read first"] as const) {
  it(`fences a pending share in both ownership read orders: ${order}`, async () => {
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
  });
}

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
  // longer describes it.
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
