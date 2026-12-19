import { expect, it } from "vite-plus/test";

import { appShareNetworkContentPadding } from "./appshareNetworkLayout";

it.each([
  [
    "zero insets and no clearance",
    { top: 0, bottom: 0, left: 0, right: 0 },
    0,
    { paddingTop: 16, paddingBottom: 36, paddingLeft: 20, paddingRight: 20 },
  ],
  [
    "keeps left and right insets separate",
    { top: 0, bottom: 0, left: 30, right: 44 },
    0,
    { paddingTop: 16, paddingBottom: 36, paddingLeft: 30, paddingRight: 44 },
  ],
  [
    "clamps both horizontal insets to the 20 minimum",
    { top: 0, bottom: 0, left: 4, right: 4 },
    0,
    { paddingTop: 16, paddingBottom: 36, paddingLeft: 20, paddingRight: 20 },
  ],
  [
    "bottom inset 34 becomes 52",
    { top: 0, bottom: 34, left: 0, right: 0 },
    0,
    { paddingTop: 16, paddingBottom: 52, paddingLeft: 20, paddingRight: 20 },
  ],
  [
    "bottom inset 4 becomes 36",
    { top: 0, bottom: 4, left: 0, right: 0 },
    0,
    { paddingTop: 16, paddingBottom: 36, paddingLeft: 20, paddingRight: 20 },
  ],
  [
    "bottom inset -5 clamps to 36",
    { top: 0, bottom: -5, left: 0, right: 0 },
    0,
    { paddingTop: 16, paddingBottom: 36, paddingLeft: 20, paddingRight: 20 },
  ],
  [
    "clearance 10 adds to the bottom only",
    { top: 0, bottom: 34, left: 0, right: 0 },
    10,
    { paddingTop: 16, paddingBottom: 62, paddingLeft: 20, paddingRight: 20 },
  ],
  [
    "top inset leaves paddingTop at 16",
    { top: 47, bottom: 0, left: 0, right: 0 },
    0,
    { paddingTop: 16, paddingBottom: 36, paddingLeft: 20, paddingRight: 20 },
  ],
])("%s", (_name, insets, clearance, expected) => {
  expect(appShareNetworkContentPadding(insets, clearance)).toEqual(expected);
});
