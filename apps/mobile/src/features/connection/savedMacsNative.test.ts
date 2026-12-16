/**
 * The saved-Mac read goes through the same optional Expo resolver as the
 * connection runtime, and an absent module is simply an empty list.
 */

import { expect, it, vi } from "vite-plus/test";

const expo = vi.hoisted(() => ({ native: null as unknown }));

vi.mock("expo", () => ({ requireOptionalNativeModule: () => expo.native }));

it("reads saved Macs through the optional Expo resolver", async () => {
  expo.native = {
    getMacs: () =>
      JSON.stringify([
        { peer: "p1", macId: "mac-1", name: "Studio" },
        { peer: "p2", macId: "mac-2", name: "Office" },
      ]),
  };
  const { readSavedMacs } = await import("./savedMacsNative");
  expect(readSavedMacs()).toEqual([
    { macId: "mac-1", name: "Studio" },
    { macId: "mac-2", name: "Office" },
  ]);
});

it("returns nothing when the optional module is absent", async () => {
  expo.native = null;
  const { readSavedMacs } = await import("./savedMacsNative");
  expect(readSavedMacs()).toEqual([]);
});
