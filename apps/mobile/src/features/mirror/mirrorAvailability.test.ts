/**
 * The optional Expo capability: importing the Mirror facade and its view must
 * never throw, and every call stays inert when the native module, a method or
 * the native view is absent.
 */

import { expect, it, vi } from "vite-plus/test";

const expo = vi.hoisted(() => ({
  native: null as unknown,
  viewThrows: true,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => expo.native,
  requireNativeView: () => {
    if (expo.viewThrows) throw new Error("no native view");
    return () => null;
  },
}));

async function loadMirror() {
  vi.resetModules();
  return import("../../../modules/appshare-mirror/src/index.ts");
}

it("imports and stays inert without the optional native module", async () => {
  expo.native = null;
  const mirror = await loadMirror();
  expect(await mirror.isHomeMirrorAvailable()).toBe(false);
  await expect(mirror.getAppShareMirror().getConnectionState()).rejects.toMatchObject({
    code: "notConnected",
  });
  // Both import-time exports exist without a native module or native view.
  expect(mirror.AppShareMirror).toBeDefined();
  expect(mirror.AppShareMirrorView).toBeDefined();
  const subscription = mirror.getAppShareMirror().addListener("onConnectionStateChanged", () => {});
  expect(typeof subscription.remove).toBe("function");
});

it("rejects missing methods on a partial native module", async () => {
  expo.native = {};
  const mirror = await loadMirror();
  expect(await mirror.isHomeMirrorAvailable()).toBe(false);
  await expect(mirror.getAppShareMirror().connect("mac-1", "attempt-1")).rejects.toMatchObject({
    code: "notConnected",
  });
  await expect(
    mirror.getAppShareMirror().disconnect({ attempt: "attempt-1" }),
  ).rejects.toMatchObject({ code: "notConnected" });
});
