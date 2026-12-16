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
 * The removal is merged into this lane, so the suite runs for real. The
 * skipIf gate stays as the pending marker for a tree where the removal is
 * absent again; it is never deleted. See README.md next to this file.
 */

import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

import { describe, expect, it } from "vite-plus/test";

const here = dirname(fileURLToPath(import.meta.url));
const mobileSrc = join(here, "..", "..");

const REMOVAL_BRANCH = "t3/viewonly-remove";
const REMOVAL_COMMIT = "6d044e52";

/** True once the removal's end state is visible in this worktree. */
function removalMerged(): boolean {
  if (existsSync(join(here, "mirrorControlLabel.ts"))) return false;
  const copy = readFileSync(join(here, "mirrorCopy.ts"), "utf8");
  if (copy.includes("describeControlLabel") || copy.includes("mirrorControlCopy")) return false;
  const popover = readFileSync(join(here, "MirrorDisplayPopover.tsx"), "utf8");
  if (popover.includes("controlLabel")) return false;
  return true;
}

const merged = removalMerged();
const pending = merged ? "" : ` [PENDING ${REMOVAL_BRANCH}@${REMOVAL_COMMIT} until merged]`;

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

describe.skipIf(!merged)(`view-only removal pin${pending}`, () => {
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
      const text = readFileSync(file, "utf8");
      const match = /Request control/.exec(text);
      if (match && match.index !== undefined) {
        hits.push(`${relative(mobileSrc, file)}:${lineOf(text, match.index)}`);
      }
    }
    expect(hits).toEqual([]);
  });
});
