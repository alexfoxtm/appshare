import * as NodeChildProcess from "node:child_process";
import * as NodeFSP from "node:fs/promises";
import * as NodeModule from "node:module";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import type { ExpoConfig } from "expo/config";
import { AndroidConfig, compileModsAsync, withPlugins } from "expo/config-plugins";
import { expect, it } from "vite-plus/test";

import withAndroidFoldConfigChanges, {
  FOLD_CONFIG_CHANGES,
  withFoldConfigChanges,
} from "./withAndroidFoldConfigChanges.cjs";

const require = NodeModule.createRequire(import.meta.url);

const TEMPLATE_CONFIG_CHANGES =
  "keyboard|keyboardHidden|orientation|screenSize|screenLayout|uiMode|smallestScreenSize|assetsPaths";

it("adds the one field the Expo template leaves out", () => {
  expect(withFoldConfigChanges(TEMPLATE_CONFIG_CHANGES)).toBe(`${TEMPLATE_CONFIG_CHANGES}|density`);
});

it("keeps the rest of the fields and an order that is already complete", () => {
  const complete = "orientation|screenSize|smallestScreenSize|screenLayout|density";
  expect(withFoldConfigChanges(complete)).toBe(complete);
  expect(withFoldConfigChanges("keyboard|density|assetsPaths")).toBe(
    "keyboard|density|assetsPaths|orientation|screenSize|smallestScreenSize|screenLayout",
  );
  expect(withFoldConfigChanges(undefined)).toBe(FOLD_CONFIG_CHANGES.join("|"));
  expect(withFoldConfigChanges("")).toBe(FOLD_CONFIG_CHANGES.join("|"));
});

it.each([
  ["null", null, FOLD_CONFIG_CHANGES.join("|")],
  ["separator-only tokens", " | ", FOLD_CONFIG_CHANGES.join("|")],
  [
    "padded fields",
    " orientation | screenSize ",
    "orientation|screenSize|smallestScreenSize|screenLayout|density",
  ],
  [
    "empty segments",
    "orientation||screenSize|",
    "orientation|screenSize|smallestScreenSize|screenLayout|density",
  ],
  [
    "padded existing order",
    " density | keyboard ",
    "density|keyboard|orientation|screenSize|smallestScreenSize|screenLayout",
  ],
] as const)("merges %s configChanges", (_label, existing, expected) => {
  expect(withFoldConfigChanges(existing)).toBe(expected);
});

type MainActivity = ReturnType<typeof AndroidConfig.Manifest.getMainActivityOrThrow>;

const manifestCases: ReadonlyArray<{
  name: string;
  change: string | null | undefined;
  expected: string;
}> = [
  {
    name: "template",
    change: undefined,
    expected: `${TEMPLATE_CONFIG_CHANGES}|density`,
  },
  {
    name: "missing attribute",
    change: null,
    expected: FOLD_CONFIG_CHANGES.join("|"),
  },
  {
    name: "already complete",
    change: FOLD_CONFIG_CHANGES.join("|"),
    expected: FOLD_CONFIG_CHANGES.join("|"),
  },
  {
    name: "partial and padded",
    change: " keyboard | density ",
    expected: "keyboard|density|orientation|screenSize|smallestScreenSize|screenLayout",
  },
];

it.each(manifestCases)(
  "merges the fold fields into the prebuilt MainActivity for $name",
  async ({ change, expected }) => {
    const projectRoot = await NodeFSP.mkdtemp(NodePath.join(NodeOS.tmpdir(), "appshare-fold-"));
    try {
      NodeChildProcess.execFileSync("tar", [
        "-xf",
        require.resolve("expo/template.tgz"),
        "--strip-components=1",
        "-C",
        projectRoot,
        "package/android",
      ]);
      const manifestPath = NodePath.join(projectRoot, "android/app/src/main/AndroidManifest.xml");
      if (change !== undefined) {
        const manifest = await AndroidConfig.Manifest.readAndroidManifestAsync(manifestPath);
        const mainActivity: MainActivity = AndroidConfig.Manifest.getMainActivityOrThrow(manifest);
        if (change === null) {
          Reflect.deleteProperty(mainActivity.$, "android:configChanges");
        } else {
          mainActivity.$["android:configChanges"] = change;
        }
        await AndroidConfig.Manifest.writeAndroidManifestAsync(manifestPath, manifest);
      }
      const config = {
        name: "AppShare",
        slug: "appshare",
        plugins: [],
        _internal: { projectRoot },
      } as ExpoConfig;
      await compileModsAsync(withPlugins(config, [withAndroidFoldConfigChanges]), {
        projectRoot,
        platforms: ["android"],
      });
      const patched = await AndroidConfig.Manifest.readAndroidManifestAsync(manifestPath);
      const mainActivity = AndroidConfig.Manifest.getMainActivityOrThrow(patched);
      expect(String(mainActivity.$["android:configChanges"])).toBe(expected);
    } finally {
      await NodeFSP.rm(projectRoot, { recursive: true, force: true });
    }
  },
);
