/**
 * Protected-data readiness gates startup storage on a locked iOS launch, so
 * these rows pin both exports: the synchronous answer, the one cached promise
 * per launch, and every way that promise settles (activation, native check) or
 * stays pending.
 */

import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

type AppStateListener = (state: string) => void;

const env = vi.hoisted(() => ({
  platform: "ios" as string,
  appState: "active" as string,
  listeners: [] as Array<{ listener: AppStateListener; remove: ReturnType<typeof vi.fn> }>,
  nativeCheck: undefined as (() => Promise<boolean>) | undefined,
}));

vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return env.platform;
    },
  },
  AppState: {
    get currentState() {
      return env.appState;
    },
    addEventListener: (_event: string, listener: AppStateListener) => {
      const subscription = {
        listener,
        remove: vi.fn(() => {
          env.listeners = env.listeners.filter((entry) => entry !== subscription);
        }),
      };
      env.listeners.push(subscription);
      return subscription;
    },
  },
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () =>
    env.nativeCheck ? { isProtectedDataAvailable: env.nativeCheck } : undefined,
}));

// The readiness promise is cached at module scope, so every case imports a
// fresh module.
async function loadProtectedData(): Promise<typeof import("./protectedData")> {
  vi.resetModules();
  return import("./protectedData");
}

function setAppState(next: string) {
  env.appState = next;
  for (const entry of env.listeners.slice()) entry.listener(next);
}

// Reports whether a promise settled after its pending microtasks drain, without
// waiting on one that may never settle.
async function settleState(promise: Promise<void>): Promise<"pending" | "resolved" | "rejected"> {
  let state: "pending" | "resolved" | "rejected" = "pending";
  void promise.then(
    () => {
      state = "resolved";
    },
    () => {
      state = "rejected";
    },
  );
  await Promise.resolve();
  await Promise.resolve();
  return state;
}

beforeEach(() => {
  env.platform = "ios";
  env.appState = "active";
  env.listeners = [];
  env.nativeCheck = undefined;
});

describe("isProtectedDataAvailableSync", () => {
  it("is true off iOS even in the background", async () => {
    env.platform = "android";
    env.appState = "background";
    const { isProtectedDataAvailableSync } = await loadProtectedData();
    expect(isProtectedDataAvailableSync()).toBe(true);
  });

  it("is true on iOS while active", async () => {
    const { isProtectedDataAvailableSync } = await loadProtectedData();
    expect(isProtectedDataAvailableSync()).toBe(true);
  });

  it("is false on iOS in the background", async () => {
    env.appState = "background";
    const { isProtectedDataAvailableSync } = await loadProtectedData();
    expect(isProtectedDataAvailableSync()).toBe(false);
  });
});

describe("whenProtectedDataAvailable", () => {
  it("resolves immediately when the sync answer is available, without subscribing or checking natively", async () => {
    env.nativeCheck = vi.fn(async () => false);
    const { whenProtectedDataAvailable } = await loadProtectedData();

    await expect(whenProtectedDataAvailable()).resolves.toBeUndefined();

    expect(env.listeners).toHaveLength(0);
    expect(env.nativeCheck).not.toHaveBeenCalled();
  });

  it("returns the same cached promise for a second call", async () => {
    const { whenProtectedDataAvailable } = await loadProtectedData();

    const first = whenProtectedDataAvailable();
    const second = whenProtectedDataAvailable();

    expect(second).toBe(first);
    await expect(first).resolves.toBeUndefined();
  });

  it("stays pending through inactive and background changes on a locked launch, then resolves on active and removes the subscription", async () => {
    env.appState = "background";
    const { whenProtectedDataAvailable } = await loadProtectedData();

    const ready = whenProtectedDataAvailable();
    const subscription = env.listeners[0];

    expect(await settleState(ready)).toBe("pending");
    setAppState("inactive");
    expect(await settleState(ready)).toBe("pending");
    setAppState("background");
    expect(await settleState(ready)).toBe("pending");

    setAppState("active");

    await expect(ready).resolves.toBeUndefined();
    expect(subscription?.remove).toHaveBeenCalledOnce();
    expect(env.listeners).toHaveLength(0);
  });

  it("resolves early when the native check reports available", async () => {
    env.appState = "background";
    env.nativeCheck = vi.fn(async () => true);
    const { whenProtectedDataAvailable } = await loadProtectedData();

    const ready = whenProtectedDataAvailable();
    const subscription = env.listeners[0];

    await expect(ready).resolves.toBeUndefined();
    expect(env.nativeCheck).toHaveBeenCalledOnce();
    expect(subscription?.remove).toHaveBeenCalledOnce();
    expect(env.listeners).toHaveLength(0);
  });

  it.each([
    ["resolves false", async () => false],
    [
      "rejects",
      async () => {
        throw new Error("protected data locked");
      },
    ],
  ])("keeps waiting for activation when the native check %s", async (_label, check) => {
    env.appState = "background";
    env.nativeCheck = vi.fn(check);
    const { whenProtectedDataAvailable } = await loadProtectedData();

    const ready = whenProtectedDataAvailable();
    const subscription = env.listeners[0];

    expect(await settleState(ready)).toBe("pending");

    setAppState("active");

    await expect(ready).resolves.toBeUndefined();
    expect(subscription?.remove).toHaveBeenCalledOnce();
  });

  it("keeps the cached promise resolved after a later lock", async () => {
    env.appState = "background";
    env.nativeCheck = vi.fn(async () => true);
    const { whenProtectedDataAvailable } = await loadProtectedData();

    const ready = whenProtectedDataAvailable();
    await expect(ready).resolves.toBeUndefined();

    setAppState("background");

    expect(await settleState(ready)).toBe("resolved");
    expect(whenProtectedDataAvailable()).toBe(ready);
  });
});
