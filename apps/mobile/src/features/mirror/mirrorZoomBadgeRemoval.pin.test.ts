/**
 * Regression pin for #334: the Mirror zoom badge and its placement planner left
 * the stream so nothing overlays the picture. Their files stay deleted and no
 * mirror source names them again.
 */

import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

import { expect, it } from "vite-plus/test";

const here = NodePath.dirname(NodeURL.fileURLToPath(import.meta.url));

function collectSources(dir: string, out: string[] = []): string[] {
  for (const entry of NodeFS.readdirSync(dir)) {
    if (entry === "node_modules") continue;
    const full = NodePath.join(dir, entry);
    if (NodeFS.statSync(full).isDirectory()) {
      collectSources(full, out);
    } else if (
      (full.endsWith(".ts") || full.endsWith(".tsx")) &&
      !full.endsWith(".pin.test.ts") &&
      !full.endsWith(".pin.test.tsx")
    ) {
      out.push(full);
    }
  }
  return out;
}

it("keeps the zoom chip and its planner deleted", () => {
  for (const file of ["MirrorZoomChip.tsx", "mirrorZoomChipLayout.ts", "mirrorZoomChip.test.ts"]) {
    expect(NodeFS.existsSync(NodePath.join(here, file)), file).toBe(false);
  }
});

it("keeps the removed zoom badge identifiers out of the mirror sources", () => {
  const forbidden = [
    /\bMirrorZoomChip\b/,
    /\bderiveZoomChipRect\b/,
    /\bmirrorZoomChipLayout\b/,
    /\bMIRROR_ZOOM_CHIP_SIZE\b/,
    /\bMIRROR_ZOOM_CHIP_INSET\b/,
  ];
  const hits: string[] = [];
  for (const file of collectSources(here)) {
    const text = NodeFS.readFileSync(file, "utf8");
    for (const pattern of forbidden) {
      const match = pattern.exec(text);
      if (match) hits.push(`${NodePath.relative(here, file)}: ${match[0]}`);
    }
  }
  expect(hits).toEqual([]);
});
