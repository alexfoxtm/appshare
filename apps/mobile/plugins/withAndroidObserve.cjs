const { withSettingsGradle } = require("expo/config-plugins");

const projectIdPattern = /^[\da-f]{8}-[\da-f]{4}-[1-8][\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/i;
const autolink = "expoAutolinking.useExpoModules()";
const exclude = 'expoAutolinking.exclude = (expoAutolinking.exclude ?: []) + ["expo-observe"]\n';

module.exports = function withAndroidObserve(config) {
  return withSettingsGradle(config, (config) => {
    // Observe requires an EAS project ID during native module creation, before JS can opt out.
    const projectId = config.extra?.eas?.projectId;
    const configured = typeof projectId === "string" && projectIdPattern.test(projectId);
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
