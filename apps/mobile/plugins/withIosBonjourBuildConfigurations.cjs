const fs = require("node:fs/promises");
const { createRequire } = require("node:module");
const path = require("node:path");
const { IOSConfig, withFinalizedMod } = require("expo/config-plugins");

const plist = createRequire(require.resolve("expo/config-plugins"))("@expo/plist").default;
const expoLocalNetworkPhase = "[Expo Dev Launcher] Strip Local Network Keys for Release";

module.exports = function withIosBonjourBuildConfigurations(config) {
  // Expo reads the Release plist on later prebuilds. Keep that path as the canonical input.
  return withFinalizedMod(config, [
    "ios",
    async (cfg) => {
      const { projectRoot, platformProjectRoot, projectName } = cfg.modRequest;
      const project = IOSConfig.XcodeUtils.getPbxproj(projectRoot);
      const { target } = IOSConfig.XcodeUtils.getApplicationNativeTarget({ project, projectName });
      const configurationListId = target.buildConfigurationList;
      const [, debug] = IOSConfig.XcodeUtils.getBuildConfigurationForListIdAndName(project, {
        configurationListId,
        buildConfiguration: "Debug",
      });
      const [, release] = IOSConfig.XcodeUtils.getBuildConfigurationForListIdAndName(project, {
        configurationListId,
        buildConfiguration: "Release",
      });
      const releasePath = release.buildSettings.INFOPLIST_FILE.replaceAll('"', "");
      const debugPath = path.join(path.dirname(releasePath), "Info.Debug.plist");
      const absoluteReleasePath = path.join(platformProjectRoot, releasePath);
      const debugPlist = plist.parse(await fs.readFile(absoluteReleasePath, "utf8"));
      const releasePlist = {
        ...debugPlist,
        NSBonjourServices: debugPlist.NSBonjourServices.filter(
          (service) => service.toLowerCase().replace(/\.$/, "") !== "_expo._tcp",
        ),
      };

      debug.buildSettings.INFOPLIST_FILE = JSON.stringify(debugPath);

      // Xcode owns the processed plist. Remove the Expo phase that tries to mutate it.
      const scripts = project.hash.project.objects.PBXShellScriptBuildPhase;
      target.buildPhases = target.buildPhases.filter(({ value, comment }) => {
        if (comment !== expoLocalNetworkPhase) return true;
        delete scripts[value];
        delete scripts[`${value}_comment`];
        return false;
      });
      await fs.writeFile(path.join(platformProjectRoot, debugPath), plist.build(debugPlist));
      await fs.writeFile(absoluteReleasePath, plist.build(releasePlist));
      await fs.writeFile(project.filepath, project.writeSync());
      return cfg;
    },
  ]);
};
