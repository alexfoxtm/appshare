const {
  withAndroidStyles,
  withAppBuildGradle,
  withGradleProperties,
  withSettingsGradle,
} = require("expo/config-plugins");

function escaped(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function inject(config, anchor, code, marker = "AppShare Home") {
  const file = config.modResults;
  const begin = `// ${marker} begin`;
  const end = `// ${marker} end`;
  const block = new RegExp(`^${escaped(begin)}\\n[\\s\\S]*?^${escaped(end)}\\n`, "gm");
  const clean = file.contents.replace(block, "");
  if (file.language !== "groovy" || clean.split(anchor).length !== 2) {
    throw new Error(`Unexpected Android project layout for ${marker}.`);
  }
  file.contents = clean.replace(anchor, () => `${begin}\n${code}\n${end}\n${anchor}`);
  return config;
}

function setProperty(mod, key, value) {
  const matches = mod.modResults.filter((entry) => entry.type === "property" && entry.key === key);
  if (matches.length > 1) {
    throw new Error(`Duplicate Gradle property ${key}.`);
  }
  if (matches.length === 1) {
    matches[0].value = value;
  } else {
    mod.modResults.push({ type: "property", key, value });
  }
}

module.exports = function withAppShareHomeAndroid(config, { enabled }) {
  if (
    typeof enabled !== "boolean" ||
    (enabled && config.android?.package !== "dev.appshare.android.debug")
  ) {
    throw new Error("Invalid AppShare Home selection.");
  }
  if (enabled) {
    // Screens positions the capped sheet within the current display or hinge pane.
    // Material's side insets otherwise overwrite that offset after measurement.
    config = withAndroidStyles(config, (mod) => {
      const resources = mod.modResults.resources;
      const modal = "Widget.Material3.BottomSheet.Modal";
      resources.style = (resources.style ?? []).filter((style) => style.$?.name !== modal);
      resources.style.push({
        $: { name: modal, parent: "Widget.Material3.BottomSheet" },
        item: [
          { _: "@dimen/m3_bottom_sheet_modal_elevation", $: { name: "android:elevation" } },
          { _: "false", $: { name: "marginLeftSystemWindowInsets" } },
          { _: "false", $: { name: "marginRightSystemWindowInsets" } },
        ],
      });
      return mod;
    });

    // The embedded engine is verified for arm64-v8a only in this release. The
    // property is a default: an explicit -P still wins, and required staging
    // refuses any ABI without a pinned slice (there is no armeabi-v7a slice).
    config = withGradleProperties(config, (mod) => {
      setProperty(mod, "reactNativeArchitectures", "arm64-v8a");
      setProperty(mod, "appshareNetworkLibs", "required");
      return mod;
    });
  }
  const live = enabled && process.env.APPSHARE_HOME_MIRROR === "1";
  const settings = `
def homeSelected = ${enabled}
if (homeSelected) {
    def tasks = gradle.startParameter.taskNames
    def emulatorDebug = gradle.startParameter.projectProperties.get("appshareEmulatorDebug") == "true"
    def debugBuild = emulatorDebug && !tasks.isEmpty() && tasks.every { it == "clean" || it == ":app:clean" ||
          it ==~ /(:app:)?(assemble|bundle|compile|process|merge|check|generate)Debug[A-Za-z]*/ } &&
          tasks.any { it.contains("Debug") }
    if (!debugBuild && (System.getenv("APPSHARE_HOME_PAIRING") != "1" ||
        (System.getenv("APPSHARE_HOME_MIRROR") == "1") != ${live} ||
        tasks.isEmpty() || !tasks.every { it == "clean" || it == ":app:clean" ||
          it ==~ /(:app:)?(assemble|bundle|compile|process|merge|check|generate)Release[A-Za-z]*/ } ||
        !tasks.any { it.contains("Release") })) {
        throw new GradleException("AppShare Home requires an explicit matching release build")
    }
    include ':appshare-lan'
    project(':appshare-lan').projectDir = file('../android-libraries/appshare-lan')
}
expoAutolinking.exclude = (expoAutolinking.exclude ?: []) +
    (homeSelected ? [] : ["appshare-network", "appshare-home"])
gradle.settingsEvaluated { settings ->
    ["appshare-home": "../modules/appshare-home/android", "appshare-lan": "../android-libraries/appshare-lan",
     "appshare-mirror": "../modules/appshare-mirror/android", "appshare-network": "../modules/appshare-network/android"].each { name, path ->
        def expected = name == "appshare-mirror" || homeSelected
        def child = settings.findProject(":" + name)
        def dir = new File(settings.settingsDir, path).canonicalFile
        if ((child != null) != expected || (child != null && child.projectDir.canonicalFile != dir) ||
            settings.rootProject.children.count { it.projectDir.canonicalFile == dir } != (expected ? 1 : 0)) {
            throw new GradleException("Unexpected AppShare Android project " + name)
        }
    }
}`;
  config = withSettingsGradle(config, (mod) =>
    inject(mod, "extensions.configure(com.facebook.react.ReactSettingsExtension)", settings),
  );

  const consumer = `
def homeSelected = ${enabled}
if (homeSelected) {
    androidComponents.beforeVariants(androidComponents.selector().all()) { variant ->
        def emulatorDebug = providers.gradleProperty("appshareEmulatorDebug").orElse("false").get().toBoolean()
        if (variant.name != "release" && !(emulatorDebug && variant.name == "debug")) variant.enable = false
    }
    androidComponents.finalizeDsl { dsl ->
        if (dsl.defaultConfig.applicationId != "dev.appshare.android.debug") {
            throw new GradleException("Unexpected Home application identity")
        }
        dsl.defaultConfig.minSdk = 34
        dsl.defaultConfig.manifestPlaceholders["appShareHomeMirror"] = "${live}"
    }
    def requestedAbis = (providers.gradleProperty("reactNativeArchitectures").orElse("").get() ?: "")
        .split(",").collect { it.trim() }.findAll { it }
    if (requestedAbis.isEmpty()) {
        throw new GradleException("AppShare Home requires explicit reactNativeArchitectures")
    }
    if (requestedAbis.contains("armeabi-v7a")) {
        throw new GradleException("AppShare Home has no armeabi-v7a engine slice")
    }
    if (providers.gradleProperty("appshareNetworkLibs").orElse("").get().trim().toLowerCase(Locale.ROOT) != "required") {
        throw new GradleException("AppShare Home requires appshareNetworkLibs=required")
    }
}
gradle.projectsEvaluated {
    def expo = rootProject.project(":expo")
    def generatedExpo = expo.tasks.named("generatePackagesList")
    def generatedRn = tasks.named("generateAutolinkingPackageList")
    def guard = tasks.register("verifyAppShareProviders") {
        dependsOn generatedExpo, generatedRn
        doLast {
            def providers = generatedExpo.get().outputs.files.asFileTree.matching { include "**/ExpoModulesPackageList.kt" }.singleFile.text
            def rn = generatedRn.get().outputs.files.asFileTree.matching { include "**/PackageList.java" }.singleFile.text
            def main = fileTree("src/main").matching { include "**/MainApplication.kt" }.singleFile.text
            def homePackage = "expo.modules.appsharehome.AppShareHomePackage()"
            def homeModule = "expo.modules.appsharehome.AppShareHomeModule::class.java"
            def mirrorModule = "expo.modules.appsharemirror.AppShareMirrorModule::class.java"
            def networkPackage = "expo.modules.appsharenetwork.AppShareNetworkPackage"
            def networkModule = "expo.modules.appsharenetwork.AppShareNetworkModule::class.java"
            def networkLines = providers.readLines().findAll { it.contains("appsharenetwork") }
            if (providers.count(homeModule) != (homeSelected ? 1 : 0) ||
                providers.count(homePackage) != (homeSelected ? 1 : 0) ||
                providers.count(mirrorModule) != 1 ||
                providers.contains(networkPackage) ||
                networkLines.size() != (homeSelected ? 1 : 0) ||
                networkLines.any { !it.contains(networkModule) } ||
                (rn + main) =~ /AppShare(Home|Network|Mirror)(Module|Package)/ ||
                main.count("ApplicationLifecycleDispatcher.onApplicationCreate(this)") != 1) {
                throw new GradleException("Invalid AppShare providers")
            }
            if (homeSelected) {
                def home = rootProject.project(":appshare-home")
                def implementation = home.configurations.findByName("implementation")
                if (implementation == null ||
                    !implementation.dependencies.any { it.name == "appshare-network" }) {
                    throw new GradleException("AppShare Home does not depend on AppShare Network")
                }
            }
        }
    }
    [expo, project].each { owner ->
        owner.tasks.matching { it.name ==~ /compile.*(Kotlin|JavaWithJavac)/ }.configureEach {
            dependsOn guard
            doFirst {
                if (!guard.get().state.executed || guard.get().state.skipped) {
                    throw new GradleException("AppShare provider checks did not run")
                }
            }
        }
    }
}`;
  return withAppBuildGradle(config, (mod) => inject(mod, "\nandroid {", consumer));
};
