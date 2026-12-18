/**
 * The Mirror phone region vocabulary: every region is named once, in the order
 * the stage draws it, and the stage actually wires each name.
 */

import * as NodeFS from "node:fs";
import * as NodeURL from "node:url";

import { describe, expect, test } from "vite-plus/test";

import {
  MIRROR_PHONE_REGIONS,
  mirrorRegionAccessibility,
  mirrorRegionLabel,
} from "./mirror-regions";

const source = (path: string) =>
  NodeFS.readFileSync(NodeURL.fileURLToPath(new NodeURL.URL(path, import.meta.url)), "utf8");

/** Every `<MirrorRegion region="...">` in a source file, in source order. */
function wiredRegions(text: string): string[] {
  return [...text.matchAll(/<MirrorRegion\b[^>]*?\bregion="([^"]+)"/gs)].map((match) => match[1]!);
}

describe("Mirror phone regions", () => {
  test("names every region once, in the order the stage draws them", () => {
    expect(MIRROR_PHONE_REGIONS).toEqual([
      "toolbar",
      "modifierKeys",
      "picture",
      "trackpad",
      "windows",
      "apps",
    ]);
    expect(new Set(MIRROR_PHONE_REGIONS).size).toBe(MIRROR_PHONE_REGIONS.length);
  });

  test("labels each region for VoiceOver through gt, never blank", () => {
    expect(MIRROR_PHONE_REGIONS.map(mirrorRegionLabel)).toEqual([
      "Toolbar",
      "Modifier keys",
      "Picture",
      "Trackpad",
      "Windows",
      "Apps",
    ]);
    for (const region of MIRROR_PHONE_REGIONS) {
      expect(mirrorRegionLabel(region).trim()).not.toBe("");
    }
  });

  test("a region root is a named semantic group container, not a merged leaf", () => {
    expect(mirrorRegionAccessibility("picture")).toEqual({
      accessibilityLabel: "Picture",
      accessibilityContainerType: "semanticGroup",
    });
    expect(mirrorRegionAccessibility("picture")).not.toHaveProperty("accessible");
  });

  test("the stage wires every region, in the drawn order", () => {
    const drawn = [
      ...wiredRegions(source("../mirror/MirrorStage.tsx")),
      ...wiredRegions(source("../mirror/MirrorInstalledApps.tsx")),
    ];
    expect(drawn).toEqual([...MIRROR_PHONE_REGIONS]);
  });
});
