/**
 * Regression pin for the view-only removal (`t3/viewonly-remove`, 6d044e52).
 *
 * The removal deletes the user-selectable view-only identifiers from the
 * mobile mirror source: the `mirrorControlLabel` module (and its
 * `MirrorControlLabel` types), `describeControlLabel`, the `ControlAccessLabel`
 * chip, the `controlLabel` prop, and their `mirrorControlCopy` copy. The
 * Display card states no input mode afterwards; input affordances come from
 * the live control grant alone.
 *
 * This pin scans the source files themselves (not a snapshot), so any
 * reintroduction anywhere under `apps/mobile/src` fails it.
 *
 * The removal is merged into this lane, so the suite always runs: a
 * reintroduced identifier is a failure, never a skip. See README.md next to
 * this file.
 */

import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

import { describe, expect, it } from "vite-plus/test";

const here = dirname(fileURLToPath(import.meta.url));
const mobileSrc = join(here, "..", "..");

function collectSources(dir: string, out: string[] = []): string[] {
  for (const entry of readdirSync(dir)) {
    if (entry === "node_modules") continue;
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) {
      collectSources(full, out);
    } else if ((full.endsWith(".ts") || full.endsWith(".tsx")) && !full.includes(".pin.test.")) {
      out.push(full);
    }
  }
  return out;
}

function lineOf(text: string, offset: number): number {
  let line = 1;
  for (let i = 0; i < offset; i += 1) {
    if (text[i] === "\n") line += 1;
  }
  return line;
}

describe("view-only removal pin", () => {
  it("keeps the removed view-only identifiers out of the mobile mirror source", () => {
    const forbidden = [
      /\bmirrorControlLabel\b/,
      /\bMirrorControlLabel\b/,
      /\bdescribeControlLabel\b/,
      /\bControlAccessLabel\b/,
      /\bcontrolLabel\b/,
      /\bmirrorControlCopy\b/,
    ];
    const hits: string[] = [];
    for (const file of collectSources(mobileSrc)) {
      const text = readFileSync(file, "utf8");
      for (const pattern of forbidden) {
        const match = pattern.exec(text);
        if (match && match.index !== undefined) {
          hits.push(`${relative(mobileSrc, file)}:${lineOf(text, match.index)}: ${match[0]}`);
        }
      }
    }
    expect(hits).toEqual([]);
  });

  it("keeps the view-only label module and its vectors deleted", () => {
    expect(existsSync(join(here, "mirrorControlLabel.ts"))).toBe(false);
    expect(existsSync(join(here, "mirrorControlLabel.test.ts"))).toBe(false);
  });

  it("offers no Request control button or menu row in any phase", () => {
    const hits: string[] = [];
    for (const file of collectSources(mobileSrc)) {
      // Tests name the removed surface to assert its absence; the behavioral
      // check lives in useMirrorSession.test.tsx.
      if (file.endsWith(".test.ts") || file.endsWith(".test.tsx")) continue;
      const text = readFileSync(file, "utf8");
      for (const pattern of [
        /\bRequest control\b/i,
        /\brequestMirrorControl\b/,
        /\bcanRequestMirrorControl\b/,
        /\bonRequestControl\b/,
      ]) {
        const match = pattern.exec(text);
        if (match && match.index !== undefined) {
          hits.push(`${relative(mobileSrc, file)}:${lineOf(text, match.index)}: ${match[0]}`);
        }
      }
    }
    expect(hits).toEqual([]);
  });
});
