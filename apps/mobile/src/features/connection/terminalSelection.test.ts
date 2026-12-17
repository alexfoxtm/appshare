import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

import type { Row } from "../../connection/homePairing";

const harness = vi.hoisted(() => ({
  appState: "active" as string,
  listeners: new Map<string, Set<(state: string) => void>>(),
}));

vi.mock("react-native", () => ({
  AppState: {
    get currentState() {
      return harness.appState;
    },
    addEventListener: (event: string, listener: (state: string) => void) => {
      const listeners = harness.listeners.get(event) ?? new Set();
      listeners.add(listener);
      harness.listeners.set(event, listeners);
      return { remove: () => listeners.delete(listener) };
    },
  },
}));

function emit(event: string, value: string) {
  for (const listener of harness.listeners.get(event) ?? []) listener(value);
}

type Route = { name: string; key: string; params?: unknown };

function makeNavigation(focused = true) {
  const stateListeners = new Set<
    (event: { data: { state: { index: number; routes: Route[] } } }) => void
  >();
  return {
    focused,
    navigate: vi.fn(),
    isFocused() {
      return this.focused;
    },
    addListener(
      event: string,
      listener: (event: { data: { state: { index: number; routes: Route[] } } }) => void,
    ) {
      expect(event).toBe("state");
      stateListeners.add(listener);
      return () => stateListeners.delete(listener);
    },
    emitState(routes: Route[], index = routes.length - 1) {
      for (const listener of stateListeners) listener({ data: { state: { index, routes } } });
    },
  };
}

function row(overrides: Partial<Row> = {}): Row {
  return {
    state: "saved",
    source: "wifi",
    macId: "MACMACMACMACMAC1",
    name: "Alex's MacBook",
    revision: "rev-1",
    ...overrides,
  } as Row;
}

async function loadModule() {
  vi.resetModules();
  return import("./terminalSelection");
}

type Navigation = Parameters<Awaited<ReturnType<typeof loadModule>>["launchTerminal"]>[0];

beforeEach(() => {
  harness.appState = "active";
  harness.listeners.clear();
});

afterEach(() => {
  vi.useRealTimers();
});

it("refuses to launch when the app is not active or the screen is not focused", async () => {
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  harness.appState = "background";
  launchTerminal(navigation as unknown as Navigation, row());
  expect(navigation.navigate).not.toHaveBeenCalled();

  harness.appState = "active";
  navigation.focused = false;
  launchTerminal(navigation as unknown as Navigation, row());
  expect(navigation.navigate).not.toHaveBeenCalled();
  expect(consumeTerminal(undefined, "route-1")).toBe(false);
});

it("refuses rows that are not a saved Wi-Fi or Network Mac", async () => {
  const { launchTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row({ state: "re-pair-required" }));
  launchTerminal(navigation as unknown as Navigation, row({ source: "legacy" }));
  expect(navigation.navigate).not.toHaveBeenCalled();
});

it("binds one press to the first destination route and admits it once", async () => {
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row());
  expect(navigation.navigate).toHaveBeenCalledWith(
    "HomeTerminal",
    expect.objectContaining({
      selection: expect.objectContaining({ macId: "MACMACMACMACMAC1", revision: "rev-1" }),
      // The Terminal header names the Mac it is attached to, so the press
      // carries the saved row's own name.
      macName: "Alex's MacBook",
    }),
  );
  const selection = navigation.navigate.mock.calls[0]?.[1]?.selection;
  expect(selection).toBeDefined();

  navigation.emitState([{ name: "HomeTerminal", key: "route-1", params: { selection } }]);
  expect(consumeTerminal(selection, "route-1")).toBe(true);
  // The handoff is one-use: a retained route cannot reissue it.
  expect(consumeTerminal(selection, "route-1")).toBe(false);
});

it("expires when the top route is not the bound destination", async () => {
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row());
  const selection = navigation.navigate.mock.calls[0]?.[1]?.selection;
  // The first destination binds the route key.
  navigation.emitState([{ name: "HomeTerminal", key: "route-1", params: { selection } }]);
  // A later top route retires the handoff instead of leaving it pending.
  navigation.emitState([{ name: "Connections", key: "route-2" }]);
  expect(consumeTerminal(selection, "route-1")).toBe(false);
});

it("admits only the route key the press was bound to", async () => {
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row());
  const selection = navigation.navigate.mock.calls[0]?.[1]?.selection;
  navigation.emitState([{ name: "HomeTerminal", key: "route-1", params: { selection } }]);
  expect(consumeTerminal(selection, "route-2")).toBe(false);
});

it("expires on app blur and on a real background change", async () => {
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row());
  const first = navigation.navigate.mock.calls[0]?.[1]?.selection;
  emit("blur", "inactive");
  expect(consumeTerminal(first, "route-1")).toBe(false);

  launchTerminal(navigation as unknown as Navigation, row());
  const second = navigation.navigate.mock.calls[1]?.[1]?.selection;
  harness.appState = "background";
  emit("change", "background");
  expect(consumeTerminal(second, "route-1")).toBe(false);
});

it("refuses admission when the app became inactive after the press", async () => {
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row());
  const selection = navigation.navigate.mock.calls[0]?.[1]?.selection;
  harness.appState = "inactive";
  expect(consumeTerminal(selection, "route-1")).toBe(false);
});

it("expires the press after five seconds", async () => {
  vi.useFakeTimers();
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row());
  const selection = navigation.navigate.mock.calls[0]?.[1]?.selection;
  vi.advanceTimersByTime(4_999);
  expect(consumeTerminal(selection, "route-1")).toBe(true);

  launchTerminal(navigation as unknown as Navigation, row());
  const second = navigation.navigate.mock.calls[1]?.[1]?.selection;
  vi.advanceTimersByTime(5_000);
  expect(consumeTerminal(second, "route-1")).toBe(false);
});

it("keeps only the newest press", async () => {
  const { launchTerminal, consumeTerminal } = await loadModule();
  const navigation = makeNavigation();

  launchTerminal(navigation as unknown as Navigation, row());
  const first = navigation.navigate.mock.calls[0]?.[1]?.selection;
  launchTerminal(navigation as unknown as Navigation, row());
  const second = navigation.navigate.mock.calls[1]?.[1]?.selection;

  expect(first).not.toBe(second);
  expect(consumeTerminal(first, "route-1")).toBe(false);
  expect(consumeTerminal(second, "route-1")).toBe(true);
});
