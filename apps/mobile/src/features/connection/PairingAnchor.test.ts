import { expect, it, vi } from "vite-plus/test";

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => ({}),
  requireNativeView: () => () => null,
}));

vi.mock("react-native", () => ({
  Platform: { OS: "ios" },
}));

import { isPairingAnchorTag, newMountToken } from "./PairingAnchor";

it("admits only a positive int32 Fabric tag", () => {
  expect(isPairingAnchorTag(1)).toBe(true);
  expect(isPairingAnchorTag(42)).toBe(true);
  expect(isPairingAnchorTag(2 ** 31 - 1)).toBe(true);

  for (const value of [null, undefined, 0, -1, 1.5, 2 ** 31, true, "5", Number.NaN]) {
    expect(isPairingAnchorTag(value), String(value)).toBe(false);
  }
});

it("never reuses a mount token", () => {
  const tokens = new Set(Array.from({ length: 50 }, () => newMountToken()));
  expect(tokens.size).toBe(50);
});
