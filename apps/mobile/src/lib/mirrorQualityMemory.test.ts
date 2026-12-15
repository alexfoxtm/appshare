import { expect, it } from "vite-plus/test";

import {
  forgetMirrorMacQuality,
  rememberMirrorQuality,
  sanitizeMirrorQualityMap,
} from "./mirrorQualityMemory";

it("keeps only positive picks for known rows, keyed by Mac", () => {
  expect(sanitizeMirrorQualityMap(undefined)).toBeUndefined();
  expect(
    sanitizeMirrorQualityMap({
      "mac-a": { maxFPS: 120, captureScale: 2 },
      "mac-b": { maxFPS: 0, captureScale: "retina", other: 3 },
      "": { maxFPS: 60 },
      "mac-c": {},
    }),
  ).toEqual({ "mac-a": { maxFPS: 120, captureScale: 2 } });
});

it("remembers one row, keeps the others and forgets on Auto", () => {
  expect(rememberMirrorQuality(undefined, "mac-a", "maxFPS", 120)).toEqual({
    "mac-a": { maxFPS: 120 },
  });
  // Same pick twice saves nothing.
  expect(rememberMirrorQuality({ "mac-a": { maxFPS: 120 } }, "mac-a", "maxFPS", 120)).toEqual({
    "mac-a": { maxFPS: 120 },
  });
  expect(rememberMirrorQuality({ "mac-a": { maxFPS: 120 } }, "mac-a", "captureScale", 1)).toEqual({
    "mac-a": { maxFPS: 120, captureScale: 1 },
  });
  // Auto drops only its row, and the Mac once its rows are gone.
  expect(
    rememberMirrorQuality({ "mac-a": { maxFPS: 120, captureScale: 1 } }, "mac-a", "maxFPS", null),
  ).toEqual({ "mac-a": { captureScale: 1 } });
  expect(rememberMirrorQuality({ "mac-a": { maxFPS: 120 } }, "mac-a", "maxFPS", null)).toEqual({});
  // Empty identities and invalid values never persist.
  expect(rememberMirrorQuality(undefined, "", "maxFPS", 120)).toBeUndefined();
  expect(rememberMirrorQuality(undefined, "mac-a", "maxFPS", 0)).toBeUndefined();
});

it("forgets one Mac's quality entry and keeps the others", () => {
  expect(forgetMirrorMacQuality(undefined, "mac-a")).toBeUndefined();
  expect(forgetMirrorMacQuality({ "mac-b": { maxFPS: 60 } }, "mac-a")).toEqual({
    "mac-b": { maxFPS: 60 },
  });
  expect(
    forgetMirrorMacQuality(
      { "mac-a": { maxFPS: 120 }, "mac-b": { maxFPS: 60 } },
      "mac-a",
    ),
  ).toEqual({ "mac-b": { maxFPS: 60 } });
});
