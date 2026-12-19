/**
 * Regression pin for #361 (landed in #372): leaving Fill for Fit changes the
 * picture slot in the same breath as the zoom command, so that command applies
 * whole instead of animating and letting a resize or touch strand the drawing
 * at an intermediate zoom (Fit at 1.4x). The native views cannot be hosted in
 * vitest, so the Swift and Kotlin contracts are pinned at the source level.
 */

import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

import { expect, it } from "vite-plus/test";

const here = NodePath.dirname(NodeURL.fileURLToPath(import.meta.url));
const mobileRoot = NodePath.join(here, "..", "..", "..");
const mirrorRoot = NodePath.join(mobileRoot, "modules", "appshare-mirror");

const iosView = NodeFS.readFileSync(
  NodePath.join(mirrorRoot, "ios", "AppShareMirrorView.swift"),
  "utf8",
);
const iosAnimation = NodeFS.readFileSync(
  NodePath.join(mirrorRoot, "ios", "MirrorZoomAnimation.swift"),
  "utf8",
);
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
const androidAnimation = NodeFS.readFileSync(
  NodePath.join(
    mirrorRoot,
    "android",
    "src",
    "main",
    "java",
    "expo",
    "modules",
    "appsharemirror",
    "MirrorZoomAnimation.kt",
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

const fitWiring = [
  {
    name: "iOS",
    marker: "func fit(animated: Bool)",
    baseChanged: "let baseChanged = base != MirrorBaseScale.fit",
    assignBase: "base = MirrorBaseScale.fit",
    gate: "MirrorZoomAnimation.plan( animated: MirrorZoomAnimation.animates(animated: animated, baseChanged: baseChanged),",
  },
  {
    name: "Android",
    marker: "fun fit(animated: Boolean = true)",
    baseChanged: "val baseChanged = base != MirrorBaseScale.FIT",
    assignBase: "base = MirrorBaseScale.FIT",
    gate: "return moveZoomTo( picture, ceilingZoom, null, MirrorGeometry.MIN_ZOOM, MirrorZoomAnimation.animates(animated, baseChanged), )",
  },
] as const;

it.each(fitWiring)(
  "$name fit() computes the base change before switching to Fit and gates motion on it",
  ({ marker, baseChanged, assignBase, gate }) => {
    const source = marker.startsWith("func ") ? iosView : androidView;
    const body = compact(bracedBlock(source, marker));
    const computedAt = body.indexOf(baseChanged);
    const assignedAt = body.indexOf(assignBase, computedAt + baseChanged.length);
    expect(computedAt, baseChanged).toBeGreaterThanOrEqual(0);
    expect(assignedAt, `${baseChanged} before ${assignBase}`).toBeGreaterThan(computedAt);
    expect(body, gate).toContain(gate);
  },
);

it.each([
  {
    name: "iOS",
    source: iosAnimation,
    marker: "static func animates(animated: Bool, baseChanged: Bool) -> Bool",
    expected:
      "static func animates(animated: Bool, baseChanged: Bool) -> Bool { animated && !baseChanged }",
  },
  {
    name: "Android",
    source: androidAnimation,
    marker: "fun animates(animated: Boolean, baseChanged: Boolean): Boolean",
    expected:
      "fun animates(animated: Boolean, baseChanged: Boolean): Boolean = animated && !baseChanged",
  },
] as const)(
  "$name animates applies only a same-base zoom in frames",
  ({ source, marker, expected }) => {
    const compacted = compact(source);
    expect(compacted, marker).toContain(expected);
  },
);
