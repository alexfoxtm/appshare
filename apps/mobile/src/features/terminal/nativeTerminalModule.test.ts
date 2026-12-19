/** Pins the native terminal bridge's caching and failure memory: a wrong cache means a
 * terminal that never renders, or a retry storm against a broken binary.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

const MODULE_NAME = "T3TerminalSurface";

interface ExpoMock {
  requireNativeView?: unknown;
  requireOptionalNativeModule?: unknown;
}

let expo: ExpoMock;

async function loadModule() {
  vi.resetModules();
  vi.doMock("expo", () => ({
    requireNativeView: expo.requireNativeView,
    requireOptionalNativeModule: expo.requireOptionalNativeModule,
  }));
  const module = await import("./nativeTerminalModule");
  const { NativeViewResolutionError } = await import("../../native/nativeViewResolutionError");
  return { ...module, NativeViewResolutionError };
}

function setViewConfig() {
  vi.stubGlobal("expo", {
    getViewConfig: (moduleName: string) => (moduleName === MODULE_NAME ? {} : undefined),
  });
}

function removeViewConfig() {
  vi.stubGlobal("expo", undefined);
}

const View = () => null;

beforeEach(() => {
  expo = {};
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.doUnmock("expo");
  vi.resetModules();
  vi.restoreAllMocks();
});

describe("resolveNativeTerminalSurfaceView", () => {
  it("returns null and does not require the native view without an Expo view config", async () => {
    const requireNativeView = vi.fn();
    expo = { requireNativeView, requireOptionalNativeModule: () => null };
    removeViewConfig();

    const { resolveNativeTerminalSurfaceView } = await loadModule();

    expect(resolveNativeTerminalSurfaceView()).toBeNull();
    expect(requireNativeView).not.toHaveBeenCalled();
  });

  it("caches a successful resolution instead of requiring the view again", async () => {
    const requireNativeView = vi.fn(() => View);
    expo = { requireNativeView, requireOptionalNativeModule: () => null };
    setViewConfig();

    const { resolveNativeTerminalSurfaceView } = await loadModule();

    expect(resolveNativeTerminalSurfaceView()).toBe(View);
    expect(resolveNativeTerminalSurfaceView()).toBe(View);
    expect(requireNativeView).toHaveBeenCalledOnce();
    expect(requireNativeView).toHaveBeenCalledWith(MODULE_NAME);
  });

  it("returns null, logs the module name and cause, and remembers a throwing resolution", async () => {
    const cause = new Error("native view exploded");
    const requireNativeView = vi.fn(() => {
      throw cause;
    });
    const consoleError = vi.spyOn(console, "error").mockImplementation(() => {});
    expo = { requireNativeView, requireOptionalNativeModule: () => null };
    setViewConfig();

    const { resolveNativeTerminalSurfaceView, NativeViewResolutionError } = await loadModule();

    expect(resolveNativeTerminalSurfaceView()).toBeNull();
    expect(resolveNativeTerminalSurfaceView()).toBeNull();

    expect(requireNativeView).toHaveBeenCalledOnce();
    expect(consoleError).toHaveBeenCalledOnce();
    const logged = consoleError.mock.calls[0]?.[0];
    expect(logged).toBeInstanceOf(NativeViewResolutionError);
    expect(logged).toMatchObject({ nativeModuleName: MODULE_NAME, cause });
  });

  it("does not remember a missing view config as a failure", async () => {
    const requireNativeView = vi.fn(() => View);
    expo = { requireNativeView, requireOptionalNativeModule: () => null };
    removeViewConfig();

    const { resolveNativeTerminalSurfaceView } = await loadModule();

    expect(resolveNativeTerminalSurfaceView()).toBeNull();
    expect(requireNativeView).not.toHaveBeenCalled();

    setViewConfig();

    expect(resolveNativeTerminalSurfaceView()).toBe(View);
    expect(requireNativeView).toHaveBeenCalledOnce();
  });
});

describe("hasNativeTerminalSurface", () => {
  it("is true exactly when the view resolves", async () => {
    expo = { requireNativeView: vi.fn(() => View), requireOptionalNativeModule: () => null };
    removeViewConfig();

    const { hasNativeTerminalSurface, resolveNativeTerminalSurfaceView } = await loadModule();

    expect(resolveNativeTerminalSurfaceView()).toBeNull();
    expect(hasNativeTerminalSurface()).toBe(false);

    setViewConfig();

    expect(resolveNativeTerminalSurfaceView()).toBe(View);
    expect(hasNativeTerminalSurface()).toBe(true);
  });
});

describe("supportsNativeTerminalOutput", () => {
  it("is false when the optional native module is missing", async () => {
    expo = { requireNativeView: vi.fn(() => View), requireOptionalNativeModule: () => null };
    setViewConfig();

    const { supportsNativeTerminalOutput } = await loadModule();

    expect(supportsNativeTerminalOutput()).toBe(false);
  });

  it.each([
    ["absent", {}],
    ["zero", { outputRevision: 0 }],
    ["negative", { outputRevision: -1 }],
  ])("is false when outputRevision is %s", async (_label, nativeModule) => {
    expo = {
      requireNativeView: vi.fn(() => View),
      requireOptionalNativeModule: () => nativeModule,
    };
    setViewConfig();

    const { supportsNativeTerminalOutput } = await loadModule();

    expect(supportsNativeTerminalOutput()).toBe(false);
  });

  it("is false when the view does not resolve", async () => {
    expo = {
      requireNativeView: vi.fn(() => View),
      requireOptionalNativeModule: () => ({ outputRevision: 1 }),
    };
    removeViewConfig();

    const { supportsNativeTerminalOutput } = await loadModule();

    expect(supportsNativeTerminalOutput()).toBe(false);
  });

  it("is true when outputRevision is at least 1 and the view resolves", async () => {
    expo = {
      requireNativeView: vi.fn(() => View),
      requireOptionalNativeModule: () => ({ outputRevision: 1 }),
    };
    setViewConfig();

    const { supportsNativeTerminalOutput } = await loadModule();

    expect(supportsNativeTerminalOutput()).toBe(true);
  });

  it("is false when requireOptionalNativeModule throws", async () => {
    expo = {
      requireNativeView: vi.fn(() => View),
      requireOptionalNativeModule: () => {
        throw new Error("native module exploded");
      },
    };
    setViewConfig();

    const { supportsNativeTerminalOutput } = await loadModule();

    expect(supportsNativeTerminalOutput()).toBe(false);
  });
});

describe("getNativeTerminalHardwareKeyRevision", () => {
  it("returns the module's hardware key revision", async () => {
    expo = { requireOptionalNativeModule: () => ({ hardwareKeyRevision: 4 }) };

    const { getNativeTerminalHardwareKeyRevision } = await loadModule();

    expect(getNativeTerminalHardwareKeyRevision()).toBe(4);
  });

  it("returns null when the module is absent", async () => {
    expo = { requireOptionalNativeModule: () => null };

    const { getNativeTerminalHardwareKeyRevision } = await loadModule();

    expect(getNativeTerminalHardwareKeyRevision()).toBeNull();
  });

  it("returns null when the require throws", async () => {
    expo = {
      requireOptionalNativeModule: () => {
        throw new Error("native module exploded");
      },
    };

    const { getNativeTerminalHardwareKeyRevision } = await loadModule();

    expect(getNativeTerminalHardwareKeyRevision()).toBeNull();
  });

  it("returns null when requireOptionalNativeModule is unavailable", async () => {
    expo = {};

    const { getNativeTerminalHardwareKeyRevision } = await loadModule();

    expect(getNativeTerminalHardwareKeyRevision()).toBeNull();
  });
});
