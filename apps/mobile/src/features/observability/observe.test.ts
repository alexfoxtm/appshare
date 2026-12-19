/**
 * Observe is configured from three inputs that arrive at different times: the
 * optional native module, the build's Observe configuration and the saved
 * preference. These cases pin which one wins, and when dispatch runs.
 */

import * as NodeModule from "node:module";
import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

const state = vi.hoisted(() => {
  const configure = vi.fn();
  const dispatchEvents = vi.fn(async () => {});
  const reportError = vi.fn();
  return {
    native: null as unknown,
    extra: undefined as Record<string, unknown> | undefined,
    observeConfigured: false,
    observe: { configure, dispatchEvents, reportError },
    configure,
    dispatchEvents,
    reportError,
    loadPreferences: vi.fn(async () => ({}) as { crashReportsEnabled?: boolean }),
  };
});

vi.mock("expo", () => ({ requireOptionalNativeModule: () => state.native }));
vi.mock("expo-constants", () => ({
  default: {
    expoConfig: {
      get extra() {
        return state.extra;
      },
    },
  },
}));
vi.mock("expo-observe", () => ({ Observe: state.observe }));
vi.mock("../../../plugins/lib/observeConfig.cjs", () => ({
  isObserveConfigured: () => state.observeConfigured,
}));
vi.mock("../../persistence/imperative", () => ({ loadPreferences: state.loadPreferences }));

const nodeRequire = NodeModule.createRequire(import.meta.url);
const expoObservePath = nodeRequire.resolve("expo-observe");

// observe.ts loads expo-observe with a raw require, which bypasses Vitest's module
// mocker, so the mocked module above is also placed in Node's require cache.
function mockRawExpoObserve() {
  nodeRequire.cache[expoObservePath] = {
    id: expoObservePath,
    filename: expoObservePath,
    loaded: true,
    exports: { Observe: state.observe },
  } as unknown as NodeJS.Module;
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, resolve, reject };
}

// Import-time work runs through dynamic imports and promise chains with no timers.
async function drain(turns = 10) {
  for (let turn = 0; turn < turns; turn += 1) await Promise.resolve();
}

interface LoadOptions {
  readonly native?: unknown;
  readonly extra?: Record<string, unknown>;
  readonly observeConfigured?: boolean;
  readonly dev?: boolean;
  readonly preferences?: () => Promise<{ crashReportsEnabled?: boolean }>;
}

async function loadObserve(options: LoadOptions = {}) {
  state.native = options.native === undefined ? {} : options.native;
  state.extra = options.extra ?? {};
  state.observeConfigured = options.observeConfigured ?? true;
  state.loadPreferences.mockImplementation(options.preferences ?? (async () => ({})));
  mockRawExpoObserve();
  vi.stubGlobal("__DEV__", options.dev ?? false);
  vi.resetModules();
  return import("./observe");
}

const warnings: unknown[][] = [];

beforeEach(() => {
  warnings.length = 0;
  vi.spyOn(console, "warn").mockImplementation((...args: unknown[]) => {
    warnings.push(args);
  });
  state.configure.mockReset();
  state.dispatchEvents.mockReset();
  state.dispatchEvents.mockImplementation(async () => {});
  state.reportError.mockReset();
  state.loadPreferences.mockReset();
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

it("stays inert without the native module", async () => {
  const observe = await loadObserve({ native: null });
  expect(observe.crashReportingAvailable).toBe(false);
  await drain();
  await observe.setCrashReportsEnabled(true);
  await drain();
  expect(state.configure).not.toHaveBeenCalled();
  expect(state.dispatchEvents).not.toHaveBeenCalled();
  expect(state.loadPreferences).not.toHaveBeenCalled();
  expect(observe.crashReportsEnabled()).toBe(false);
});

it("configures off when Observe is present but the build is not configured", async () => {
  const observe = await loadObserve({ observeConfigured: false });
  expect(observe.crashReportingAvailable).toBe(false);
  await drain();
  expect(state.configure).toHaveBeenCalledExactlyOnceWith({ dispatchingEnabled: false });

  state.configure.mockClear();
  await observe.setCrashReportsEnabled(true);
  expect(state.dispatchEvents).not.toHaveBeenCalled();
  expect(state.configure).toHaveBeenCalledExactlyOnceWith({ dispatchingEnabled: false });
});

it.each([
  {
    label: "a string app variant",
    extra: { appVariant: "development" },
    expected: { dispatchingEnabled: true, environment: "development" },
  },
  {
    label: "no string app variant",
    extra: { appVariant: 7 },
    expected: { dispatchingEnabled: true },
  },
])("enables dispatching before configuring with $label", async ({ extra, expected }) => {
  const observe = await loadObserve({
    extra,
    preferences: async () => ({ crashReportsEnabled: false }),
  });
  await drain();
  state.configure.mockClear();
  state.dispatchEvents.mockClear();

  const dispatch = deferred<void>();
  state.dispatchEvents.mockReturnValueOnce(dispatch.promise);
  const enabling = observe.setCrashReportsEnabled(true);
  expect(state.dispatchEvents).toHaveBeenCalledOnce();
  expect(state.configure).not.toHaveBeenCalled();

  dispatch.resolve();
  await enabling;
  expect(state.configure).toHaveBeenCalledExactlyOnceWith(expected);
});

it("applies only the newest enabling configuration", async () => {
  const observe = await loadObserve({
    preferences: async () => ({ crashReportsEnabled: false }),
  });
  await drain();
  state.configure.mockClear();

  const staleDispatch = deferred<void>();
  const currentDispatch = deferred<void>();
  state.dispatchEvents
    .mockReturnValueOnce(staleDispatch.promise)
    .mockReturnValueOnce(currentDispatch.promise);
  const stale = observe.setCrashReportsEnabled(true);
  const current = observe.setCrashReportsEnabled(true);

  expect(state.dispatchEvents).toHaveBeenCalledTimes(2);
  expect(state.configure).not.toHaveBeenCalled();
  currentDispatch.resolve();
  await current;
  expect(state.configure).toHaveBeenCalledExactlyOnceWith({ dispatchingEnabled: true });

  staleDispatch.resolve();
  await stale;
  expect(state.configure).toHaveBeenCalledOnce();
  expect(observe.crashReportsEnabled()).toBe(true);
});

it("disables without dispatching", async () => {
  const observe = await loadObserve({
    preferences: async () => ({ crashReportsEnabled: false }),
  });
  await drain();
  state.configure.mockClear();
  state.dispatchEvents.mockClear();

  await observe.setCrashReportsEnabled(false);
  expect(state.dispatchEvents).not.toHaveBeenCalled();
  expect(state.configure).toHaveBeenCalledExactlyOnceWith({ dispatchingEnabled: false });
});

it("reports the last configured value", async () => {
  const observe = await loadObserve({
    preferences: async () => ({ crashReportsEnabled: false }),
  });
  await drain();
  expect(observe.crashReportsEnabled()).toBe(false);

  await observe.setCrashReportsEnabled(true);
  expect(observe.crashReportsEnabled()).toBe(true);

  await observe.setCrashReportsEnabled(false);
  expect(observe.crashReportsEnabled()).toBe(false);
});

it("applies the saved preference at import", async () => {
  const preference = deferred<{ crashReportsEnabled?: boolean }>();
  const observe = await loadObserve({ preferences: () => preference.promise });
  await drain();
  expect(state.loadPreferences).toHaveBeenCalledOnce();
  expect(state.configure).not.toHaveBeenCalled();

  preference.resolve({ crashReportsEnabled: true });
  await drain();
  expect(state.dispatchEvents).toHaveBeenCalledOnce();
  expect(state.configure).toHaveBeenCalledExactlyOnceWith({ dispatchingEnabled: true });
  expect(observe.crashReportsEnabled()).toBe(true);
});

it("keeps a preference changed before the saved one loads", async () => {
  const preference = deferred<{ crashReportsEnabled?: boolean }>();
  const observe = await loadObserve({ preferences: () => preference.promise });
  await drain();
  expect(state.loadPreferences).toHaveBeenCalledOnce();

  await observe.setCrashReportsEnabled(true);
  expect(state.configure).toHaveBeenCalledExactlyOnceWith({ dispatchingEnabled: true });

  preference.resolve({ crashReportsEnabled: false });
  await drain();
  expect(state.configure).toHaveBeenCalledOnce();
  expect(observe.crashReportsEnabled()).toBe(true);
});

it("keeps the last native configuration and warns when the preference cannot load", async () => {
  const preference = deferred<{ crashReportsEnabled?: boolean }>();
  const observe = await loadObserve({ preferences: () => preference.promise });
  await drain();
  await observe.setCrashReportsEnabled(true);
  expect(state.configure).toHaveBeenCalledExactlyOnceWith({ dispatchingEnabled: true });

  const error = new Error("storage unavailable");
  preference.reject(error);
  await drain();
  expect(state.configure).toHaveBeenCalledOnce();
  expect(observe.crashReportsEnabled()).toBe(true);
  expect(warnings).toEqual([["[observe] could not read the crash report setting", error]]);
});

it("forwards Hermes unhandled rejections outside development", async () => {
  const enablePromiseRejectionTracker = vi.fn();
  vi.stubGlobal("HermesInternal", { enablePromiseRejectionTracker });
  await loadObserve({ preferences: async () => ({ crashReportsEnabled: false }) });
  await drain();

  expect(enablePromiseRejectionTracker).toHaveBeenCalledExactlyOnceWith({
    allRejections: true,
    onUnhandled: expect.any(Function),
  });
  const rejection = new Error("unhandled");
  const tracker = enablePromiseRejectionTracker.mock.calls[0]?.[0] as {
    onUnhandled: (id: number, rejection: unknown) => void;
  };
  tracker.onUnhandled(1, rejection);
  expect(state.reportError).toHaveBeenCalledExactlyOnceWith(rejection);
});

it("leaves Hermes rejection tracking alone in development", async () => {
  const enablePromiseRejectionTracker = vi.fn();
  vi.stubGlobal("HermesInternal", { enablePromiseRejectionTracker });
  await loadObserve({ dev: true, preferences: async () => ({ crashReportsEnabled: false }) });
  await drain();
  expect(enablePromiseRejectionTracker).not.toHaveBeenCalled();
});
