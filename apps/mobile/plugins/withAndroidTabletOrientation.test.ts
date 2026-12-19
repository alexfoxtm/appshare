import * as NodeChildProcess from "node:child_process";
import * as NodeFSP from "node:fs/promises";
import * as NodeModule from "node:module";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import type { ExpoConfig } from "expo/config";
import { AndroidConfig, compileModsAsync, withPlugins } from "expo/config-plugins";
import { expect, it } from "vite-plus/test";

import withAndroidTabletOrientation from "./withAndroidTabletOrientation.cjs";

const require = NodeModule.createRequire(import.meta.url);

it("declares a multi-window-aware orientation override on the prebuilt MainActivity", async () => {
  const projectRoot = await NodeFSP.mkdtemp(
    NodePath.join(NodeOS.tmpdir(), "appshare-orientation-"),
  );
  try {
    NodeChildProcess.execFileSync("tar", [
      "-xf",
      require.resolve("expo/template.tgz"),
      "--strip-components=1",
      "-C",
      projectRoot,
      "package/android",
    ]);
    // Expo's orientation mod writes this; the plugin must delete it so a
    // split-screen or freeform window is not held to the phone's portrait.
    const manifestPath = NodePath.join(projectRoot, "android/app/src/main/AndroidManifest.xml");
    const templateManifest = await NodeFSP.readFile(manifestPath, "utf8");
    await NodeFSP.writeFile(
      manifestPath,
      templateManifest.replace(
        '<activity android:name=".MainActivity"',
        '<activity android:name=".MainActivity" android:screenOrientation="portrait"',
      ),
    );

    const config = {
      name: "AppShare",
      slug: "appshare",
      plugins: [],
      _internal: { projectRoot },
    } as ExpoConfig;
    await compileModsAsync(withPlugins(config, [withAndroidTabletOrientation]), {
      projectRoot,
      platforms: ["android"],
    });

    const mainActivity = await NodeFSP.readFile(
      NodePath.join(projectRoot, "android/app/src/main/java/com/helloworld/MainActivity.kt"),
      "utf8",
    );
    // The policy reads the window's multi-window mode and the mode change
    // re-evaluates, so entering split screen or freeform releases the lock.
    expect(mainActivity).toContain(
      "override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration)",
    );
    expect(mainActivity).toContain("inMultiWindow = isInMultiWindowMode");
    expect(mainActivity).toContain("applyTabletOrientation()");

    const manifest = await AndroidConfig.Manifest.readAndroidManifestAsync(manifestPath);
    const activity = AndroidConfig.Manifest.getMainActivityOrThrow(manifest);
    expect(activity.$["android:screenOrientation"]).toBeUndefined();
  } finally {
    await NodeFSP.rm(projectRoot, { recursive: true, force: true });
  }
});
