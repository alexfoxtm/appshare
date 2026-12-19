const { AndroidConfig, withAndroidManifest, withMainActivity } = require("expo/config-plugins");

// FULL_USER respects rotation lock. Foldables change smallestScreenWidthDp without recreating
// the activity, so configuration changes re-evaluate; onResume also restores portrait. A
// split-screen or freeform window is never asked to rotate, and onMultiWindowModeChanged
// re-evaluates when that mode changes.

const ORIENTATION_METHODS = `
  private val mirrorOrientation = expo.modules.t3nativecontrols.T3MirrorOrientation(::applyTabletOrientation)

  override fun onResume() {
    super.onResume()
    applyTabletOrientation()
  }

  override fun onDestroy() {
    mirrorOrientation.destroy(window.decorView)
    super.onDestroy()
  }

  override fun onConfigurationChanged(newConfig: Configuration) {
    super.onConfigurationChanged(newConfig)
    if (expo.modules.t3nativecontrols.T3OrientationPolicy.appliesOnConfigurationChange(
        focused = mirrorOrientation.focused,
        smallestScreenWidthDp = newConfig.smallestScreenWidthDp,
        inMultiWindow = isInMultiWindowMode,
      )) {
      applyTabletOrientation()
    }
  }

  override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration) {
    super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
    applyTabletOrientation()
  }

  private fun applyTabletOrientation() {
    val target = expo.modules.t3nativecontrols.T3OrientationPolicy.target(
      focused = mirrorOrientation.focused,
      smallestScreenWidthDp = resources.configuration.smallestScreenWidthDp,
      inMultiWindow = isInMultiWindowMode,
    )
    val requested = when (target) {
      expo.modules.t3nativecontrols.T3OrientationPolicy.Target.FULL_USER ->
        ActivityInfo.SCREEN_ORIENTATION_FULL_USER
      expo.modules.t3nativecontrols.T3OrientationPolicy.Target.PORTRAIT ->
        ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
    }
    if (requestedOrientation != requested) requestedOrientation = requested
  }
`;

const ORIENTATION_ON_CREATE_CALL = `
    applyTabletOrientation()`;

function insertAfter(contents, anchor, insertion, description) {
  const index = contents.indexOf(anchor);
  if (index === -1) {
    throw new Error(
      `withAndroidTabletOrientation: could not find ${description} in MainActivity — the Expo template changed; update the plugin anchors.`,
    );
  }
  const end = index + anchor.length;
  return contents.slice(0, end) + insertion + contents.slice(end);
}

module.exports = function withAndroidTabletOrientation(config) {
  config = withAndroidManifest(config, (nextConfig) => {
    const mainActivity = AndroidConfig.Manifest.getMainActivityOrThrow(nextConfig.modResults);
    delete mainActivity.$["android:screenOrientation"];
    return nextConfig;
  });
  return withMainActivity(config, (nextConfig) => {
    let contents = nextConfig.modResults.contents;
    if (nextConfig.modResults.language !== "kt") {
      throw new Error("withAndroidTabletOrientation: MainActivity must be Kotlin.");
    }
    if (contents.includes("SCREEN_ORIENTATION_FULL_USER")) {
      const withoutMetrics = contents.replace(
        "super.onConfigurationChanged(newConfig)\n    bindWindowDisplayMetrics()",
        "super.onConfigurationChanged(newConfig)",
      );
      if (
        !withoutMetrics.includes(ORIENTATION_METHODS) ||
        !contents.includes("mirrorOrientation.bind(window.decorView)")
      ) {
        throw new Error(
          "withAndroidTabletOrientation: unexpected existing policy; run expo prebuild with --clean.",
        );
      }
    } else {
      if (/override fun (onConfigurationChanged|onResume|onDestroy)\(/.test(contents)) {
        throw new Error(
          "withAndroidTabletOrientation: conflicting MainActivity lifecycle override.",
        );
      }
      contents = insertAfter(
        contents,
        "import android.os.Bundle",
        "\nimport android.content.pm.ActivityInfo\nimport android.content.res.Configuration",
        "the android.os.Bundle import",
      );
      contents = insertAfter(
        contents,
        "class MainActivity : ReactActivity() {",
        ORIENTATION_METHODS,
        "the MainActivity class declaration",
      );
      contents = insertAfter(
        contents,
        "super.onCreate(null)",
        "\n    mirrorOrientation.bind(window.decorView)",
        "the super.onCreate call",
      );
    }

    // Relocate the call in existing native projects too, before splash setup and React content.
    contents = contents.replace(
      /override fun onCreate\(savedInstanceState: Bundle\?\) \{[\s\S]*?\n  \}/,
      (onCreate) => onCreate.replace(/\n[ \t]*applyTabletOrientation\(\)/g, ""),
    );
    contents = insertAfter(
      contents,
      "override fun onCreate(savedInstanceState: Bundle?) {",
      ORIENTATION_ON_CREATE_CALL,
      "the onCreate declaration",
    );

    nextConfig.modResults.contents = contents;
    return nextConfig;
  });
};
