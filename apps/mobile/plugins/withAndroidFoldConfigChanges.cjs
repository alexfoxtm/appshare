const { AndroidConfig, withAndroidManifest } = require("expo/config-plugins");

/**
 * Every configuration field a fold can change while the app stays on screen:
 * the window size and layout, the smallest width, and the display density
 * (the Galaxy's cover and inner screens differ). Android recreates the
 * Activity for a field it does not find here; the recreation remounts the
 * React tree and retires the Mirror route, so an open session would reconnect.
 * Declaring them keeps a posture change a layout change.
 */
const FOLD_CONFIG_CHANGES = [
  "orientation",
  "screenSize",
  "smallestScreenSize",
  "screenLayout",
  "density",
];

/** Merges the fold fields into an existing configChanges value, keeping the rest. */
function withFoldConfigChanges(existing) {
  const tokens = String(existing ?? "")
    .split("|")
    .map((token) => token.trim())
    .filter(Boolean);
  const seen = new Set(tokens);
  for (const field of FOLD_CONFIG_CHANGES) {
    if (!seen.has(field)) {
      tokens.push(field);
      seen.add(field);
    }
  }
  return tokens.join("|");
}

module.exports = function withAndroidFoldConfigChanges(config) {
  return withAndroidManifest(config, (nextConfig) => {
    const mainActivity = AndroidConfig.Manifest.getMainActivityOrThrow(nextConfig.modResults);
    mainActivity.$["android:configChanges"] = withFoldConfigChanges(
      mainActivity.$["android:configChanges"],
    );
    return nextConfig;
  });
};

module.exports.FOLD_CONFIG_CHANGES = FOLD_CONFIG_CHANGES;
module.exports.withFoldConfigChanges = withFoldConfigChanges;
