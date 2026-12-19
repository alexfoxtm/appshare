/**
 * Regression pin for #356 (landed with #372): a touch that stops an in-flight
 * Mirror zoom animation lands a Fill drawing on its cover and clamps its pan
 * to the cover limits, while a Fit drawing is left where it stopped. The
 * native views cannot be hosted in vitest, so the Swift and Kotlin contracts
 * are pinned at the source level; the pure Swift probe covers the floor math.
 */

import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

import { describe, expect, it } from "vite-plus/test";

const here = NodePath.dirname(NodeURL.fileURLToPath(import.meta.url));
const mobileRoot = NodePath.join(here, "..", "..", "..");
const mirrorRoot = NodePath.join(mobileRoot, "modules", "appshare-mirror");

const iosView = NodeFS.readFileSync(
  NodePath.join(mirrorRoot, "ios", "AppShareMirrorView.swift"),
  "utf8",
);
const iosPinch = NodeFS.readFileSync(NodePath.join(mirrorRoot, "ios", "MirrorPinch.swift"), "utf8");
const androidView = NodeFS.readFileSync(
  NodePath.join(
    mirrorRoot,
    "android",
    "src",
    "main",
    "java",
    "expo",
    "modules",
    "appsharemirror",
    "AppShareMirrorView.kt",
  ),
  "utf8",
);

const compact = (text: string) => text.replace(/\s+/g, " ").trim();

/** The braced block following the first marker, with nested braces balanced. */
function bracedBlock(source: string, marker: string): string {
  const markerAt = source.indexOf(marker);
  expect(markerAt, marker).toBeGreaterThanOrEqual(0);
  const open = source.indexOf("{", markerAt + marker.length - 1);
  expect(open, marker).toBeGreaterThanOrEqual(0);
  let depth = 0;
  let inString = false;
  for (let index = open; index < source.length; index += 1) {
    const char = source[index];
    if (inString) {
      if (char === "\\") index += 1;
      else if (char === '"') inString = false;
      continue;
    }
    if (char === '"') inString = true;
    else if (char === "{") depth += 1;
    else if (char === "}") {
      depth -= 1;
      if (depth === 0) return source.slice(open + 1, index);
    }
  }
  throw new Error(`unbalanced braces after ${marker}`);
}

const holds = [
  {
    name: "iOS",
    view: iosView,
    marker: "private func holdBaseFloor()",
    guards: [
      "guard base == MirrorBaseScale.fill, let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return }",
    ],
    floor: "let floor = base.floor(pane: pane, picture: picture)",
    zoomGuard: "guard zoom < floor else { return }",
    landZoom: "zoom = floor",
    fitted: "let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)",
    clampPan:
      "pan = MirrorGeometry.clampPan( pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: floor))",
    touchMarker: "override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?)",
    touchSequence: "cancelZoomAnimation() holdBaseFloor()",
  },
  {
    name: "Android",
    view: androidView,
    marker: "private fun holdBaseFloor()",
    guards: [
      "if (base != MirrorBaseScale.FILL) return",
      "val picture = picture ?: return",
      "if (!MirrorGeometry.isDrawable(pane, picture)) return",
    ],
    floor: "val floor = baseFloor",
    zoomGuard: "if (zoom >= floor) return",
    landZoom: "zoom = floor",
    fitted: "val fitted = MirrorGeometry.fittedSize(pane, picture)",
    clampPan: "pan = MirrorGeometry.clampPan(pan, MirrorGeometry.panLimits(pane, fitted, floor))",
    touchMarker: "override fun onTouchEvent(event: MotionEvent): Boolean",
    touchSequence:
      "if (event.actionMasked == MotionEvent.ACTION_DOWN) { cancelZoomAnimation() holdBaseFloor() }",
  },
] as const;

describe("stopped Fill holds the base floor", () => {
  it.each(holds)("$name holdBaseFloor guards every branch before moving zoom", (row) => {
    const body = compact(bracedBlock(row.view, row.marker));
    const snippets = [
      ...row.guards,
      row.floor,
      row.zoomGuard,
      row.landZoom,
      row.fitted,
      row.clampPan,
    ];
    const positions = snippets.map((snippet) => {
      const at = body.indexOf(snippet);
      expect(at, snippet).toBeGreaterThanOrEqual(0);
      return at;
    });
    for (let index = 1; index < positions.length; index += 1) {
      expect(
        positions[index]!,
        `"${snippets[index]}" must follow "${snippets[index - 1]}"`,
      ).toBeGreaterThan(positions[index - 1]!);
    }
    // The hold floors zoom and pan only; it never changes the base mode.
    expect(body).not.toMatch(/\bbase\s*=(?!=)/);
  });

  it.each(holds)("$name touch down stops the animation before holding the floor", (row) => {
    const touch = compact(bracedBlock(row.view, row.touchMarker));
    expect(touch).toContain(row.touchSequence);
    // Only a contact start holds the floor: a hold on move or up would fight
    // the gesture it just admitted.
    // One declaration plus exactly one call site.
    expect(compact(row.view).split("holdBaseFloor()")).toHaveLength(3);
  });

  it("iOS MirrorBaseScale.floor is the single floor rule and every stroke reads it", () => {
    const scale = compact(bracedBlock(iosPinch, "enum MirrorBaseScale: Equatable"));
    expect(scale).toContain(
      "func floor(pane: MirrorGeometry.Size, picture: MirrorGeometry.Size) -> Double { self == .fill ? MirrorGeometry.coverZoom(pane: pane, picture: picture) : MirrorGeometry.minZoom }",
    );
    expect(compact(iosPinch)).toContain("self.floor = base.floor(pane: pane, picture: picture)");
  });

  it("Android baseFloor is the single Fill/Fit rule and collapses an undrawable pane to fit", () => {
    expect(compact(androidView)).toContain(
      "private val baseFloor: Double get() = if (base == MirrorBaseScale.FILL) coverZoom else MirrorGeometry.MIN_ZOOM",
    );
    const cover = compact(bracedBlock(androidView, "private val coverZoom: Double get()"));
    expect(cover).toContain("val picture = picture ?: return 1.0");
    expect(cover).toContain("return MirrorGeometry.coverZoom(pane, picture)");
  });
});
