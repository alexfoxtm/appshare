/**
 * The input-mode facade: a native build without the method stays Direct
 * Touch, the exact owner/focus/mode/revision travels unchanged, and the
 * effective-mode snapshot comes back as the native side resolved it.
 */

import { afterEach, describe, expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({ current: null as Record<string, unknown> | null }));

vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => null,
  requireOptionalNativeModule: () => native.current,
}));

async function load() {
  vi.resetModules();
  return import("./index.ts");
}

afterEach(() => {
  native.current = null;
  vi.restoreAllMocks();
});

describe("input mode API", () => {
  it("stays unavailable on a native build without the method", async () => {
    const api = await load();
    expect(api.isMirrorInputModeAvailable()).toBe(false);
    await expect(
      api.AppShareMirror.setRouteInputMode("owner", "focus", "touchpad", "revision"),
    ).rejects.toMatchObject({ code: "notConnected" });
  });

  it("forwards the exact ask and resolves the effective snapshot", async () => {
    const setRouteInputMode = vi.fn(async () => ({
      mode: "directTouch",
      requested: "touchpad",
      available: ["directTouch"],
    }));
    native.current = { setRouteInputMode };
    const api = await load();
    expect(api.isMirrorInputModeAvailable()).toBe(true);
    await expect(
      api.AppShareMirror.setRouteInputMode("owner", "focus", "touchpad", "revision"),
    ).resolves.toEqual({ mode: "directTouch", requested: "touchpad", available: ["directTouch"] });
    expect(setRouteInputMode).toHaveBeenCalledWith("owner", "focus", "touchpad", "revision");
  });

  it("normalizes a native rejection without inventing a grant", async () => {
    native.current = {
      setRouteInputMode: vi.fn(async () => {
        throw { code: "superseded", message: "rejected. → Caused by: superseded" };
      }),
    };
    const api = await load();
    await expect(
      api.AppShareMirror.setRouteInputMode("owner", "focus", "touchpad", "revision"),
    ).rejects.toEqual({ code: "superseded", message: "superseded" });
  });
});
