import { afterEach, expect, it, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  platform: "ios" as "ios" | "android",
  modulePresent: true,
  viewPresent: true,
  nativeViewCalls: 0,
  viewConfigCalls: [] as Array<{ moduleName: string; viewName: string | undefined }>,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => (harness.modulePresent ? {} : null),
  requireNativeView: () => {
    harness.nativeViewCalls += 1;
    return () => null;
  },
}));

vi.mock("react-native", () => ({
  Platform: {
    Version: 34,
    get OS() {
      return harness.platform;
    },
  },
}));

function installViewRegistry() {
  vi.stubGlobal("expo", {
    getViewConfig: (moduleName: string, viewName?: string) => {
      harness.viewConfigCalls.push({ moduleName, viewName });
      return harness.viewPresent ? {} : null;
    },
  });
}

async function loadAnchor() {
  harness.nativeViewCalls = 0;
  vi.resetModules();
  return import("./PairingAnchor");
}

afterEach(() => {
  harness.platform = "ios";
  harness.modulePresent = true;
  harness.viewPresent = true;
  harness.nativeViewCalls = 0;
  harness.viewConfigCalls.length = 0;
  vi.unstubAllGlobals();
});

it("admits only a positive int32 Fabric tag", async () => {
  const { isPairingAnchorTag } = await loadAnchor();
  expect(isPairingAnchorTag(1)).toBe(true);
  expect(isPairingAnchorTag(42)).toBe(true);
  expect(isPairingAnchorTag(2 ** 31 - 1)).toBe(true);

  for (const value of [null, undefined, 0, -1, 1.5, 2 ** 31, true, "5", Number.NaN]) {
    expect(isPairingAnchorTag(value), String(value)).toBe(false);
  }
});

it("never reuses a mount token", async () => {
  const { newMountToken } = await loadAnchor();
  const tokens = new Set(Array.from({ length: 50 }, () => newMountToken()));
  expect(tokens.size).toBe(50);
});

it("composes the Android anchor only when its named Expo view is present", async () => {
  harness.platform = "android";
  installViewRegistry();

  // Main: a registered module with the named view composes the anchor.
  let anchor = await loadAnchor();
  expect(anchor.PairingAnchor).not.toBeNull();
  expect(harness.nativeViewCalls).toBe(1);
  expect(harness.viewConfigCalls).toEqual([
    { moduleName: "AppShareHome", viewName: "PairingAnchor" },
  ]);

  // Failure: a partial module without the view stays inert, not a render crash.
  harness.viewPresent = false;
  anchor = await loadAnchor();
  expect(anchor.PairingAnchor).toBeNull();
  expect(harness.nativeViewCalls).toBe(0);

  // Failure: an absent module is refused before the view registry is asked.
  harness.modulePresent = false;
  harness.viewPresent = true;
  harness.viewConfigCalls.length = 0;
  anchor = await loadAnchor();
  expect(anchor.PairingAnchor).toBeNull();
  expect(harness.nativeViewCalls).toBe(0);
  expect(harness.viewConfigCalls).toEqual([]);

  // Both platforms require a registered view. Apple shares the Network anchor.
  harness.platform = "ios";
  harness.modulePresent = true;
  anchor = await loadAnchor();
  expect(harness.viewConfigCalls).toEqual([
    { moduleName: "AppShareNetwork", viewName: "PairingAnchor" },
  ]);
  expect(anchor.PairingAnchor).not.toBeNull();
  expect(harness.nativeViewCalls).toBe(1);
});
