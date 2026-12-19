import { expect, test } from "vite-plus/test";

import { deriveDeviceType, isDuoDevice } from "./device-type";
import type { NativeLayoutMetrics } from "./reserved-regions";

test.each([
  { isPad: false, metrics: null, expected: "phone" },
  { isPad: true, metrics: null, expected: "pad" },
  {
    isPad: false,
    metrics: { hasHinge: true, horizontalSizeClass: "compact" } as NativeLayoutMetrics,
    expected: "duo-folded",
  },
  {
    isPad: false,
    metrics: { hasHinge: true, horizontalSizeClass: "regular" } as NativeLayoutMetrics,
    expected: "duo-unfolded",
  },
  // The hinge wins over the iPad idiom, so a folded Duo is never a pad.
  {
    isPad: true,
    metrics: { hasHinge: true, horizontalSizeClass: "compact" } as NativeLayoutMetrics,
    expected: "duo-folded",
  },
  {
    isPad: true,
    metrics: { hasHinge: true, horizontalSizeClass: "regular" } as NativeLayoutMetrics,
    expected: "duo-unfolded",
  },
  {
    isPad: false,
    metrics: { hasHinge: false, horizontalSizeClass: "regular" } as NativeLayoutMetrics,
    expected: "phone",
  },
  {
    isPad: true,
    metrics: { hasHinge: false, horizontalSizeClass: "compact" } as NativeLayoutMetrics,
    expected: "pad",
  },
  // Without a hinge report, the idiom alone decides.
  {
    isPad: true,
    metrics: { horizontalSizeClass: "regular" } as NativeLayoutMetrics,
    expected: "pad",
  },
  {
    isPad: false,
    metrics: { horizontalSizeClass: "regular" } as NativeLayoutMetrics,
    expected: "phone",
  },
])("deriveDeviceType($isPad, $metrics) is $expected", ({ isPad, metrics, expected }) => {
  expect(deriveDeviceType({ isPad, metrics })).toBe(expected);
});

test.each([
  { deviceType: "duo-folded", expected: true },
  { deviceType: "duo-unfolded", expected: true },
  { deviceType: "phone", expected: false },
  { deviceType: "pad", expected: false },
])("isDuoDevice($deviceType) is $expected", ({ deviceType, expected }) => {
  expect(isDuoDevice(deviceType)).toBe(expected);
});
