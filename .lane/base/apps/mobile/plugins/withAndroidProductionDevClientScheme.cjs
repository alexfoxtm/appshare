const { AndroidConfig, withAndroidManifest } = require("expo/config-plugins");

const plugin = "withAndroidProductionDevClientScheme";

// expo-dev-client registers a slug-derived scheme (exp+<slug>) on the Android main activity so a
// dev client can be opened by URL. Its addGeneratedScheme option is a single boolean that also
// gates the iOS Info.plist entry, so it cannot scope the removal to Android production. Remove
// only the generated scheme here; the app's own schemes, intent filters and the iOS scheme stay
// intact. app.config.ts only configures this plugin for production, so development and preview
// keep the generated scheme. Mirrors expo-dev-client's getDefaultScheme.
function getDevClientScheme(config) {
  if (!config.slug || typeof config.slug !== "string") {
    throw new Error(`${plugin}: config is missing the "slug" required by expo-dev-client.`);
  }
  const scheme = config.slug.replace(/[^A-Za-z0-9+\-.]/g, "").toLowerCase();
  if (scheme.length === 0) {
    throw new Error(`${plugin}: slug "${config.slug}" has no URL-friendly characters.`);
  }
  return `exp+${scheme}`;
}

module.exports = function withAndroidProductionDevClientScheme(config) {
  const scheme = getDevClientScheme(config);
  return withAndroidManifest(config, (next) => {
    next.modResults = AndroidConfig.Scheme.removeScheme(scheme, next.modResults);
    return next;
  });
};
