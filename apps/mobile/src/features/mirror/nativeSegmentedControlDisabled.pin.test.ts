/**
 * Regression pin for #336: the native segmented control keeps individual
 * unavailable segments untappable through the `disabledIndices` prop, and
 * re-applies that state whenever the labels are rebuilt. The UIKit view has
 * no host test harness, so the contract is pinned at the Swift source level.
 */

import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

import { expect, it } from "vite-plus/test";

const here = NodePath.dirname(NodeURL.fileURLToPath(import.meta.url));
const mobileRoot = NodePath.join(here, "..", "..", "..");
const iosRoot = NodePath.join(mobileRoot, "modules", "t3-native-controls", "ios");
const viewSource = NodeFS.readFileSync(
  NodePath.join(iosRoot, "T3SegmentedControlView.swift"),
  "utf8",
);
const moduleSource = NodeFS.readFileSync(
  NodePath.join(iosRoot, "T3NativeControlsModule.swift"),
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

it("bridges disabledIndices to the native segmented control view", () => {
  const registration = compact(bracedBlock(moduleSource, "View(T3SegmentedControlView.self) {"));
  expect(registration).toContain(
    'Prop("disabledIndices") { (view: T3SegmentedControlView, value: [Int]) in view.disabledIndices = value }',
  );
});

const propertyCases = [
  {
    name: "disabledIndices",
    marker: "var disabledIndices: [Int] = [] {",
    inOrder: ["guard disabledIndices != oldValue else { return }", "updateEnabled()"],
  },
  {
    name: "labels",
    marker: "var labels: [String] = [] {",
    inOrder: [
      "guard labels != oldValue else { return }",
      "control.removeAllSegments()",
      "control.insertSegment(withTitle: label, at: index, animated: false)",
      "updateEnabled()",
      "updateSelection()",
    ],
  },
] as const;

it.each(propertyCases)("$name re-applies segment enabled state in order", ({ marker, inOrder }) => {
  const block = compact(bracedBlock(viewSource, marker));
  let cursor = 0;
  for (const statement of inOrder) {
    const at = block.indexOf(statement, cursor);
    expect(at, `${statement} in ${marker}`).toBeGreaterThanOrEqual(cursor);
    cursor = at + statement.length;
  }
});

const updateEnabledCases = [
  {
    rule: "walks only current label indices so stale disabled indices are ignored",
    statement: "for index in labels.indices",
  },
  {
    rule: "enables each segment unless its index is in disabledIndices",
    statement: "control.setEnabled(!disabledIndices.contains(index), forSegmentAt: index)",
  },
] as const;

it.each(updateEnabledCases)("updateEnabled $rule", ({ statement }) => {
  const body = compact(bracedBlock(viewSource, "private func updateEnabled() {"));
  expect(body).toContain(statement);
  expect(body.match(/setEnabled\(/g) ?? []).toHaveLength(1);
});
