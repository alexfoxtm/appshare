/**
 * The Mirror phone region vocabulary: every region is named once, in reading
 * order, and each label is the VoiceOver landmark the screen draws.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  MIRROR_PHONE_REGIONS,
  MIRROR_REGION_LABELS,
  mirrorRegionAccessibility,
  mirrorRegionLabel,
} from "./mirror-regions";

describe("Mirror phone regions", () => {
  test("names every region once, in reading order", () => {
    expect(MIRROR_PHONE_REGIONS).toEqual([
      "picture",
      "toolbar",
      "windows",
      "modifierKeys",
      "trackpad",
      "apps",
    ]);
    expect(new Set(MIRROR_PHONE_REGIONS).size).toBe(MIRROR_PHONE_REGIONS.length);
  });

  test("labels each region for VoiceOver, never blank", () => {
    expect(MIRROR_PHONE_REGIONS.map(mirrorRegionLabel)).toEqual([
      "Picture",
      "Toolbar",
      "Windows",
      "Modifier keys",
      "Trackpad",
      "Apps",
    ]);
    for (const region of MIRROR_PHONE_REGIONS) {
      expect(MIRROR_REGION_LABELS[region].trim()).not.toBe("");
    }
  });

  test("a region root is a named landmark, not a merged leaf", () => {
    expect(mirrorRegionAccessibility("picture")).toEqual({
      accessibilityRole: "summary",
      accessibilityLabel: "Picture",
    });
    expect(mirrorRegionAccessibility("picture")).not.toHaveProperty("accessible");
  });

  test("a single-surface region is one accessible element", () => {
    expect(mirrorRegionAccessibility("trackpad", { singleSurface: true })).toEqual({
      accessibilityRole: "summary",
      accessibilityLabel: "Trackpad",
      accessible: true,
    });
  });
});
