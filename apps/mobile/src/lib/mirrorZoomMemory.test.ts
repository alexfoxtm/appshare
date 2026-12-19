import { expect, it } from "vite-plus/test";

import {
  forgetMirrorMacZoomMode,
  rememberMirrorZoomMode,
  sanitizeMirrorZoomModeMap,
} from "./mirrorZoomMemory";

it("keeps only Fit or Fill, keyed by Mac", () => {
  expect(sanitizeMirrorZoomModeMap(undefined)).toBeUndefined();
  expect(
    sanitizeMirrorZoomModeMap({
      "mac-a": "fill",
      "mac-b": "cover",
      "": "fit",
      "mac-c": 1,
      "mac-d": "fit",
    }),
  ).toEqual({ "mac-a": "fill", "mac-d": "fit" });
});

it.each([
  { name: "null", value: null },
  { name: "a primitive", value: "fill" },
  { name: "an empty object", value: {} },
  { name: "only invalid entries", value: { "mac-a": "cover", "": "fit", "mac-b": 1 } },
])("sanitizeMirrorZoomModeMap rejects $name", ({ value }) => {
  expect(sanitizeMirrorZoomModeMap(value)).toBeUndefined();
});

it("remembers one Mac's mode and forgets it with the pairing", () => {
  expect(rememberMirrorZoomMode(undefined, "mac-a", "fill")).toEqual({ "mac-a": "fill" });
  // The same pick twice saves nothing, and a new pick keeps the other Macs.
  const fillA = { "mac-a": "fill" };
  expect(rememberMirrorZoomMode(fillA, "mac-a", "fill")).toBe(fillA);
  expect(rememberMirrorZoomMode(fillA, "mac-a", "fit")).toEqual({ "mac-a": "fit" });
  expect(rememberMirrorZoomMode(fillA, "mac-b", "fit")).toEqual({
    "mac-a": "fill",
    "mac-b": "fit",
  });
  // Empty identities never persist.
  expect(rememberMirrorZoomMode(undefined, "", "fill")).toBeUndefined();

  expect(forgetMirrorMacZoomMode(undefined, "mac-a")).toBeUndefined();
  const other = { "mac-b": "fit" };
  expect(forgetMirrorMacZoomMode(other, "mac-a")).toBe(other);
  const both = { "mac-a": "fill", "mac-b": "fit" };
  expect(forgetMirrorMacZoomMode(both, "mac-a")).toEqual({ "mac-b": "fit" });
  expect(both).toEqual({ "mac-a": "fill", "mac-b": "fit" });
  const only = { "mac-a": "fill" };
  expect(forgetMirrorMacZoomMode(only, "mac-a")).toEqual({});
  expect(only).toEqual({ "mac-a": "fill" });
});
