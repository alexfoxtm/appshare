const { withSettingsGradle } = require("expo/config-plugins");
const { hasValidProjectId } = require("./lib/observeConfig.cjs");

const autolink = "expoAutolinking.useExpoModules()";
const exclude = 'expoAutolinking.exclude = (expoAutolinking.exclude ?: []) + ["expo-observe"]\n';

module.exports = function withAndroidObserve(config) {
  return withSettingsGradle(config, (config) => {
    // Observe requires an EAS project ID during native module creation, before JS can opt out.
    const configured = hasValidProjectId(config.extra?.eas?.projectId);
    const contents = config.modResults.contents.replace(exclude, "");
    if (!contents.includes(autolink)) {
      throw new Error("withAndroidObserve: missing Expo autolinking in settings.gradle.");
    }
    config.modResults.contents = configured
      ? contents
      : contents.replace(autolink, exclude + autolink);
    return config;
  });
};
