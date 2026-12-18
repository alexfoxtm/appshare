import type { NativeLayoutMetrics } from "./reserved-regions";

/** Hardware type does not imply column space. Android lacks metrics and reports phone. */
export type DeviceType = "phone" | "duo-folded" | "duo-unfolded" | "pad";

export function deriveDeviceType(input: {
  readonly isPad: boolean;
  readonly metrics: NativeLayoutMetrics | null;
}): DeviceType {
  // The hinge wins over the idiom, so a Duo is one type wherever it is asked. Its fold follows the
  // window's size class; compact width includes narrow inner windows.
  if (input.metrics?.hasHinge === true) {
    return input.metrics.horizontalSizeClass === "regular" ? "duo-unfolded" : "duo-folded";
  }
  // Without a hinge the idiom only says whether the native workspace columns exist (iPad only).
  // A Duo reads as phone until the first native hinge layout.
  return input.isPad ? "pad" : "phone";
}

export function isDuoDevice(deviceType: DeviceType): boolean {
  return deviceType === "duo-folded" || deviceType === "duo-unfolded";
}
