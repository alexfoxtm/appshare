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

it("remembers one Mac's mode and forgets it with the pairing", () => {
  expect(rememberMirrorZoomMode(undefined, "mac-a", "fill")).toEqual({ "mac-a": "fill" });
  // The same pick twice saves nothing, and a new pick keeps the other Macs.
  expect(rememberMirrorZoomMode({ "mac-a": "fill" }, "mac-a", "fill")).toEqual({ "mac-a": "fill" });
  expect(rememberMirrorZoomMode({ "mac-a": "fill" }, "mac-a", "fit")).toEqual({ "mac-a": "fit" });
  expect(rememberMirrorZoomMode({ "mac-a": "fill" }, "mac-b", "fit")).toEqual({
    "mac-a": "fill",
    "mac-b": "fit",
  });
  // Empty identities never persist.
  expect(rememberMirrorZoomMode(undefined, "", "fill")).toBeUndefined();

  expect(forgetMirrorMacZoomMode(undefined, "mac-a")).toBeUndefined();
  expect(forgetMirrorMacZoomMode({ "mac-b": "fit" }, "mac-a")).toEqual({ "mac-b": "fit" });
  expect(forgetMirrorMacZoomMode({ "mac-a": "fill", "mac-b": "fit" }, "mac-a")).toEqual({
    "mac-b": "fit",
  });
});
