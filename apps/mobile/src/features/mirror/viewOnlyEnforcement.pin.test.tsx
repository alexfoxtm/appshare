/**
 * Regression pin for the view-only removal (`t3/viewonly-remove`, 6d044e52):
 * the removal takes the View-only/Control label away but the enforcement
 * stays. This pin locks the enforcement end state, which is identical before
 * and after the removal, so it runs always:
 *
 * - the initial share request still sends control:false (the route share
 *   carries no control flag; native defaults the viewer-mode request to
 *   control:false, and only one deliberate control ask carries the consent
 *   marker);
 * - input requires the armed control lease (key taps, native mode changes and
 *   the keyboard intent resolve only on the exact active presentation);
 * - a no-grant session sends no key or pointer and never asks for control.
 *
 * The behavioral cases reuse the `useMirrorSession` test shape (fake
 * `AppShareMirror` module, real hook); the wire defaults are asserted as
 * source invariants on the native session, which owns the `control` bit.
 */

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type {
  ConnectionState,
  MirrorInputModeSnapshot,
  ShareState,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";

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
    attemptCalls: string[];
    currentAttempt: () => string | null;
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
  const live: { connection: ConnectionState | null } = { connection: null };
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
    shareRoute: async (owner: string, focusId: string) => {
      if (owner !== currentAttempt) throw { code: "superseded" };
      calls.push("shareScreen");
      await gates.shareScreen.promise;
      if (focus.current !== focusId) throw { code: "cancelled" };
    },
    requestRouteControl: vi.fn(async (_owner: string, _focus: string, _revision: string) => {}),
    stopRouteControl: vi.fn(async (_owner: string, _focus: string, _revision: string) => {}),
    setRouteKeyboard: vi.fn(
      async (_owner: string, _focus: string, _visible: boolean, _revision: string) => {},
    ),
    sendRouteKey: vi.fn(
      async (_owner: string, _focus: string, _hidUsage: number, _revision: string) => {},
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
    latest = useMirrorSession(
      MAC_A,
      "revision-a",
      true,
      undefined,
      api.subscribeToRouteInactive,
      false,
      undefined,
      undefined,
      true,
      { maxFrameRate: 0, maxStreamLongEdge: 0 },
    );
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
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

async function resolveSnapshot(api: ReturnType<typeof makeApi>) {
  await act(async () => {
    api.snapshot.connection.resolve({ phase: "idle" });
    api.snapshot.sources.resolve(emptySources);
    api.snapshot.share.resolve({ phase: "none" } as ShareState);
  });
  expect(api.prepareHomeRoute).toHaveBeenCalledExactlyOnceWith(MAC_A, "revision-a");
  await act(async () => api.emit("onConnectionStateChanged", connectedA));
}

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

it("a no-grant session sends no key or pointer and asks for no control", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot(harness.api);
  harness.api.live.connection = connectedA;
  await act(async () => {
    void harness.latest().shareRoute({ target: "screen", displayId: "d1" });
  });
  await act(async () => {
    harness.api.emit("onShareStateChanged", sharingD1);
    harness.api.gates.shareScreen.resolve();
  });
  // The Mac publishes no control consent for the shared picture.
  await act(async () =>
    harness.api.emit("onSourcesChanged", {
      screen: { offered: true, canControl: false, displays: controlDisplays },
      window: { offered: false },
      siblings: [],
    }),
  );
  const control = harness.latest().control;
  expect(control.phase).not.toBe("active");
  // The local preference cannot arm any input path.
  expect(control.keys).toBeNull();
  expect(control.inputMode?.canSelect).toBe(true);
  expect(control.keyboardVisible).toBe(false);
  expect(control.canToggleKeyboard).toBe(false);
  await act(async () => {
    expect(await control.setKeyboard(true)).toBeNull();
  });
  expect(harness.api.setRouteKeyboard).not.toHaveBeenCalled();
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  expect(harness.api.setRouteInputMode).not.toHaveBeenCalled();
  expect(harness.api.requestRouteControl).not.toHaveBeenCalled();
  await harness.dispose();
});

it("input requires the armed active grant and retires with it", async () => {
  const harness = setup();
  await harness.ready();
  await harness.render();
  await resolveSnapshot(harness.api);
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
  // The one explicit open arms one ask on the first available offer.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: revision1 }),
    ),
  );
  expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
  // The Mac grants it: the lease arms the key row and native input changes.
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
  const armed = harness.latest().control;
  expect(armed.phase).toBe("active");
  const keys = armed.keys;
  if (!keys) throw new Error("key row was not offered on an active grant");
  const inputMode = armed.inputMode;
  if (!inputMode) throw new Error("input mode was not offered on an active grant");
  // The Mac revokes the grant and offers input again: the surface retires.
  await act(async () =>
    harness.api.emit(
      "onSourcesChanged",
      screenSources({ controlState: "available", controlRevision: revision2 }),
    ),
  );
  expect(harness.latest().control.phase).not.toBe("active");
  expect(harness.latest().control.keys).toBeNull();
  expect(harness.latest().control.inputMode?.mode).toBe("directTouch");
  // The stale row and switch are fenced by their presentation: nothing from
  // the old grant is sent. The phone re-asks by itself, but only after the
  // backoff, so nothing has been asked again in this tick.
  await act(async () => {
    expect(await keys.send(41)).toBeNull();
  });
  expect(harness.api.sendRouteKey).not.toHaveBeenCalled();
  await act(async () => {
    expect(await inputMode.select("touchpad")).toBeNull();
  });
  expect(harness.latest().control.inputMode?.mode).toBe("directTouch");
  expect(harness.api.setRouteInputMode).not.toHaveBeenCalled();
  expect(harness.api.requestRouteControl).toHaveBeenCalledTimes(1);
  await harness.dispose();
});

it("the initial share request still carries control:false end to end", () => {
  const here = dirname(fileURLToPath(import.meta.url));
  const mobileRoot = join(here, "..", "..", "..");
  const sessionSrc = readFileSync(join(here, "useMirrorSession.ts"), "utf8");

  // The JS route share never opts into control: no control flag is sent.
  expect(sessionSrc).not.toMatch(/control:\s*true/);
  const bridgeTypes = readFileSync(
    join(mobileRoot, "modules/appshare-mirror/src/index.ts"),
    "utf8",
  );
  const selectionBlock = bridgeTypes
    .slice(bridgeTypes.indexOf("export type RouteShareSelection"))
    .split(";")[0];
  expect(selectionBlock).not.toMatch(/control/);

  // iOS: the route share passes no control bit, so the viewer-mode request
  // defaults to control:false; only the deliberate control ask carries the
  // consent marker the Mac answers.
  const appModule = readFileSync(
    join(mobileRoot, "modules/appshare-mirror/ios/AppShareMirrorModule.swift"),
    "utf8",
  );
  const screenCase = appModule.slice(
    appModule.indexOf('case "screen":'),
    appModule.indexOf('case "macWindow":'),
  );
  expect(screenCase).toContain("shareScreen(");
  expect(screenCase).not.toMatch(/control:/);
  const mirrorSession = readFileSync(
    join(mobileRoot, "modules/appshare-mirror/ios/MirrorSession.swift"),
    "utf8",
  );
  expect(mirrorSession).toMatch(/control: control \?\? false/);
  const consent = readFileSync(
    join(mobileRoot, "modules/appshare-mirror/ios/MirrorControlConsent.swift"),
    "utf8",
  );
  expect(consent).toMatch(/controlAsk[\s\S]*?control: false/);
  expect(consent).toMatch(/mirrorControlConsent: 1/);
  // Input still arms only under the lease the grant installs.
  expect(consent).toMatch(/MirrorControlLease/);
  expect(mirrorSession).toMatch(/controlLease/);

  // Android: the route share passes control:null, which the viewer-mode
  // request maps to false.
  const androidSession = readFileSync(
    join(
      mobileRoot,
      "modules/appshare-mirror/android/src/main/java/expo/modules/appsharemirror/MirrorSession.kt",
    ),
    "utf8",
  );
  expect(androidSession).toMatch(
    /shareScreen\(displayId, null, RouteShare\(owner, focus\), preferences, epoch\)/,
  );
});
