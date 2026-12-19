/**
 * Regression pin for #565: the mobile copy touched there must not send people to the per-feature
 * Mac switches #514 removed.
 */

import * as NodeFS from "node:fs";
import * as NodePath from "node:path";
import * as NodeURL from "node:url";

import { expect, it } from "vite-plus/test";

const here = NodePath.dirname(NodeURL.fileURLToPath(import.meta.url));
const copySources = [
  NodePath.join(here, "mirrorCopy.ts"),
  NodePath.join(here, "MirrorChromeSurface.tsx"),
  NodePath.join(here, "..", "send-files", "sendFiles.ts"),
];
const removedSwitchNames = [
  "Allow sending files",
  "Allow Terminal on paired devices",
  "Use device microphones",
  "Allow microphone access on the Mac",
  "Settings → Devices",
  "Sharing → Received Files",
];

it("keeps the removed Mac switch names out of the touched mobile copy sources", () => {
  const hits: string[] = [];
  for (const file of copySources) {
    const text = NodeFS.readFileSync(file, "utf8");
    for (const name of removedSwitchNames) {
      if (text.includes(name)) hits.push(`${NodePath.relative(here, file)}: ${name}`);
    }
  }
  expect(hits).toEqual([]);
});
