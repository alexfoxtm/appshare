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

it("adds the one field the Expo template leaves out", () => {
  const template =
    "keyboard|keyboardHidden|orientation|screenSize|screenLayout|uiMode|smallestScreenSize|assetsPaths";
  expect(withFoldConfigChanges(template)).toBe(`${template}|density`);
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

it("declares every fold field on the prebuilt MainActivity", async () => {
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
    const manifest = await AndroidConfig.Manifest.readAndroidManifestAsync(
      NodePath.join(projectRoot, "android/app/src/main/AndroidManifest.xml"),
    );
    const mainActivity = AndroidConfig.Manifest.getMainActivityOrThrow(manifest);
    const declared = String(mainActivity.$["android:configChanges"]).split("|");
    expect(declared).toEqual(expect.arrayContaining([...FOLD_CONFIG_CHANGES]));
  } finally {
    await NodeFSP.rm(projectRoot, { recursive: true, force: true });
  }
});
