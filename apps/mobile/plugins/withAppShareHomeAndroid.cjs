const { withSettingsGradle, withAppBuildGradle, withAndroidStyles } = require("expo/config-plugins");

function inject(config, anchor, code) {
  const file = config.modResults;
  const clean = file.contents.replace(/^\/\/ AppShare Home begin\n[\s\S]*?^\/\/ AppShare Home end\n/gm, "");
  if (file.language !== "groovy" || clean.split(anchor).length !== 2) {
    throw new Error("Unexpected Android project layout for AppShare Home.");
  }
  file.contents = clean.replace(anchor, () => "// AppShare Home begin\n" + code + "\n// AppShare Home end\n" + anchor);
  return config;
}

module.exports = function withAppShareHomeAndroid(config, { enabled }) {
  if (typeof enabled !== "boolean" || (enabled && config.android?.package !== "dev.appshare.android.debug")) {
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
  }
  const live = enabled && process.env.APPSHARE_HOME_MIRROR === "1";
  const settings = `
def homeSelected = ${enabled}
if (homeSelected) {
    def tasks = gradle.startParameter.taskNames
    if (System.getenv("APPSHARE_HOME_PAIRING") != "1" ||
        (System.getenv("APPSHARE_HOME_MIRROR") == "1") != ${live} ||
        tasks.isEmpty() || !tasks.every { it == "clean" || it == ":app:clean" ||
          it ==~ /(:app:)?(assemble|bundle|compile|process|merge|check|generate)Release[A-Za-z]*/ } ||
        !tasks.any { it.contains("Release") }) {
        throw new GradleException("AppShare Home requires an explicit matching release build")
    }
    include ':appshare-lan'
    project(':appshare-lan').projectDir = file('../android-libraries/appshare-lan')
}
expoAutolinking.exclude = (expoAutolinking.exclude ?: []) +
    (homeSelected ? ["appshare-network"] : ["appshare-network", "appshare-home"])
gradle.settingsEvaluated { settings ->
    ["appshare-home": "../modules/appshare-home/android", "appshare-lan": "../android-libraries/appshare-lan",
     "appshare-mirror": "../modules/appshare-mirror/android", "appshare-network": "../modules/appshare-network/android"].each { name, path ->
        def expected = name == "appshare-mirror" || (homeSelected && name != "appshare-network")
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
        if (variant.name != "release") variant.enable = false
    }
    androidComponents.finalizeDsl { dsl ->
        if (dsl.defaultConfig.applicationId != "dev.appshare.android.debug") {
            throw new GradleException("Unexpected Home application identity")
        }
        dsl.defaultConfig.minSdk = 34
        dsl.defaultConfig.manifestPlaceholders["appShareHomeMirror"] = "${live}"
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
            if (providers.count("expo.modules.appsharemirror.AppShareMirrorModule::class.java") != 1 ||
                providers.count("expo.modules.appsharehome.AppShareHomeModule::class.java") != (homeSelected ? 1 : 0) ||
                providers.count("expo.modules.appsharehome.AppShareHomePackage()") != (homeSelected ? 1 : 0) ||
                providers.contains("appsharenetwork") || (rn + main) =~ /AppShare(Home|Network|Mirror)(Module|Package)/ ||
                main.count("ApplicationLifecycleDispatcher.onApplicationCreate(this)") != 1) {
                throw new GradleException("Invalid AppShare providers")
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
