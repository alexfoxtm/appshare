import { expect, test } from "vite-plus/test";

import { supportsNativeLiquidGlass } from "./native-glass-capability";

test.each([
  { platform: "ios", nativeCapabilityAvailable: true, expected: true },
  { platform: "ios", nativeCapabilityAvailable: false, expected: false },
  { platform: "android", nativeCapabilityAvailable: true, expected: false },
  { platform: "android", nativeCapabilityAvailable: false, expected: false },
  { platform: "web", nativeCapabilityAvailable: true, expected: false },
  { platform: "", nativeCapabilityAvailable: true, expected: false },
])(
  "supportsNativeLiquidGlass($platform, $nativeCapabilityAvailable) is $expected",
  ({ platform, nativeCapabilityAvailable, expected }) => {
    expect(supportsNativeLiquidGlass(platform, nativeCapabilityAvailable)).toBe(expected);
  },
);
