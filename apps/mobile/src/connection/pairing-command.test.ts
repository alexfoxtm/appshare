import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

/**
 * The one availability answer the Add Mac entry points use, on Android.
 * The native module is resolved at import, so each case resets the modules
 * and sets the shape it wants first. The switch is read per call, never cached.
 */
const shared = vi.hoisted(() => ({
  network: undefined as
    | undefined
    | {
        isPairingAvailable?: () => boolean;
        scanAndPair?: () => Promise<string>;
        cancelPairing?: () => void;
      },
  anchorVisible: true,
}));

vi.mock("react-native", () => ({ Platform: { OS: "android", Version: 34 } }));

vi.mock("expo", () => ({
  requireOptionalNativeModule: (name: string) =>
    name === "AppShareNetwork"
      ? shared.network
      : name === "AppShareHome"
        ? {
            isHomePairingAvailable: () => true,
            presentHomePairing: async () => "{}",
            cancelHomePairing: () => {},
            listHomeMacs: async () => "{}",
            forgetHomeMac: async () => "{}",
          }
        : null,
  requireNativeView: () => () => null,
}));

const moduleWith = (switchOn: () => boolean) => ({
  isPairingAvailable: switchOn,
  scanAndPair: async () => "{}",
  cancelPairing: () => {},
});

async function availability() {
  vi.resetModules();
  const command = await import("./pairing-command");
  return command.canScanPairingCode();
}

beforeEach(() => {
  shared.network = undefined;
  shared.anchorVisible = true;
  vi.stubGlobal("expo", { getViewConfig: () => (shared.anchorVisible ? {} : null) });
});

afterEach(() => {
  vi.unstubAllGlobals();
});

it("offers Scan on Android when the module, its anchor and its switch are present", async () => {
  shared.network = moduleWith(() => true);
  expect(await availability()).toBe(true);
});

it("hides Scan when the native module is missing", async () => {
  shared.network = undefined;
  expect(await availability()).toBe(false);
});

it("hides Scan when the Home anchor is missing", async () => {
  shared.network = moduleWith(() => true);
  shared.anchorVisible = false;
  expect(await availability()).toBe(false);
});

it("hides Scan while the switch is off and follows it when it turns on later", async () => {
  let on = false;
  shared.network = moduleWith(() => on);
  vi.resetModules();
  const { canScanPairingCode } = await import("./pairing-command");
  expect(canScanPairingCode()).toBe(false);
  // Same imported module: the switch is asked again on the next call.
  on = true;
  expect(canScanPairingCode()).toBe(true);
});

it("hides Scan from a build that cannot cancel a pairing", async () => {
  shared.network = {
    isPairingAvailable: () => true,
    scanAndPair: async () => "{}",
  };
  expect(await availability()).toBe(false);
});
