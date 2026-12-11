const fs = require("node:fs/promises");
const path = require("node:path");
const {
  IOSConfig,
  withAppDelegate,
  withDangerousMod,
  withMainActivity,
} = require("expo/config-plugins");

const plugin = "withAppSharePairingLinkRefusal";

function replaceOnce(contents, anchor, replacement) {
  if (contents.split(anchor).length !== 2) {
    throw new Error(`${plugin}: native template changed near ${anchor.trim()}; update the plugin.`);
  }
  return contents.replace(anchor, replacement);
}

// Reapply the current config on incremental prebuilds, including variant changes.
function applyGeneratedCode(contents, generate) {
  const start = `// Begin ${plugin}`;
  const end = `// End ${plugin}`;
  const block = (code, indent = "  ") => `${indent}${start}\n${code.trimEnd()}\n${indent}${end}\n`;
  const clean = contents.replace(new RegExp(`^ *${start}\\n[\\s\\S]*?^ *${end}\\n`, "gm"), "");
  if (clean.includes(start) || clean.includes(end)) {
    throw new Error(`${plugin}: incomplete native guard; run prebuild with --clean.`);
  }
  return generate(clean, block);
}

function applyAppDelegate(contents, schemes) {
  const appDelegate = "class AppDelegate: ExpoAppDelegate, ExpoReactNativeFactoryProvider {\n";
  const launch =
    "    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil\n  ) -> Bool {\n";
  return applyGeneratedCode(contents, (clean, block) => {
    clean = replaceOnce(
      clean,
      appDelegate,
      appDelegate +
        block(`  override func application(
    _ application: UIApplication,
    willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    super.application(application, willFinishLaunchingWithOptions: AppSharePairingLink.filter(launchOptions))
  }

  override func application(
    _ application: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any]
  ) -> Bool {
    if AppSharePairingLink.matches(url) { return true }
    return super.application(application, open: url, options: options)
  }

  override func application(
    _ application: UIApplication,
    continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([any UIUserActivityRestoring]?) -> Void
  ) -> Bool {
    if AppSharePairingLink.matches(userActivity.webpageURL) { return true }
    return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
  }

  override func application(_ application: UIApplication, didUpdate userActivity: NSUserActivity) {
    if AppSharePairingLink.matches(userActivity.webpageURL) { return }
    super.application(application, didUpdate: userActivity)
  }
`),
    );
    clean = replaceOnce(
      clean,
      launch,
      launch + block("    let launchOptions = AppSharePairingLink.filter(launchOptions)\n", "    "),
    );
    return (
      clean +
      block(
        `enum AppSharePairingLink {
  private static let schemes: Set<String> = [${schemes.map((scheme) => JSON.stringify(scheme)).join(", ")}]
  static let urlKey = UIApplication.LaunchOptionsKey(rawValue: "UIApplicationLaunchOptionsURLKey")
  static let activityKey = UIApplication.LaunchOptionsKey(rawValue: "UIApplicationLaunchOptionsUserActivityDictionaryKey")

  static func matches(_ url: URL?) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else { return false }
    let host = url.host(percentEncoded: false)?.lowercased()
    return host == "network-pair" || host == "pair"
  }

  static func filter(
    _ options: [UIApplication.LaunchOptionsKey: Any]?
  ) -> [UIApplication.LaunchOptionsKey: Any]? {
    guard var options else { return nil }
    if matches(options[urlKey] as? URL) {
      options.removeValue(forKey: urlKey)
      options.removeValue(forKey: .init(rawValue: "UIApplicationLaunchOptionsSourceApplicationKey"))
      options.removeValue(forKey: .init(rawValue: "UIApplicationLaunchOptionsAnnotationKey"))
    }
    if let activities = options[activityKey] as? [String: Any],
       activities.values.contains(where: { matches(($0 as? NSUserActivity)?.webpageURL) }) {
      options.removeValue(forKey: activityKey)
    }
    return options
  }
}
`,
        "",
      )
    );
  });
}

function applySceneDelegate(contents) {
  const sceneDelegate = "class SceneDelegate: ExpoAppSceneDelegate {\n";
  return applyGeneratedCode(contents, (clean, block) => {
    if (!clean.includes("import UIKit\n")) {
      clean = replaceOnce(clean, "internal import Expo\n", "internal import Expo\nimport UIKit\n");
    }
    return replaceOnce(
      clean,
      sceneDelegate,
      sceneDelegate +
        block(`  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    let urls = connectionOptions.urlContexts.filter { !AppSharePairingLink.matches($0.url) }
    let activities = connectionOptions.userActivities.filter { !AppSharePairingLink.matches($0.webpageURL) }
    if urls.count == connectionOptions.urlContexts.count &&
       activities.count == connectionOptions.userActivities.count {
      super.scene(scene, willConnectTo: session, options: connectionOptions)
      return
    }

    // UIKit exposes read-only connection options. Expo would copy a refused URL to RN launch
    // options before forwarding it, so start the window with filtered input when a link is refused.
    guard let windowScene = scene as? UIWindowScene,
          let appDelegate = UIApplication.shared.delegate as? AppDelegate,
          let factory = appDelegate.reactNativeFactory else { return }
    let window = UIWindow(windowScene: windowScene)
    self.window = window
    appDelegate.window = window

    var launchOptions: [UIApplication.LaunchOptionsKey: Any] = [:]
    if let url = urls.first?.url {
      launchOptions[AppSharePairingLink.urlKey] = url
    }
    if let activity = activities.first(where: { $0.activityType == NSUserActivityTypeBrowsingWeb }) {
      launchOptions[AppSharePairingLink.activityKey] = [
        "UIApplicationLaunchOptionsUserActivityTypeKey": activity.activityType,
        "UIApplicationLaunchOptionsUserActivityKey": activity,
      ]
    }
    factory.startReactNative(
      withModuleName: appDelegate.reactNativeFactoryModuleName,
      in: window,
      initialProperties: initialProperties,
      launchOptions: launchOptions.isEmpty ? nil : launchOptions
    )

    // On a cold launch Expo seeds RN through launch options and replays to AppDelegate
    // subscribers. Calling the warm scene methods here would also emit RN URL events.
    let application = UIApplication.shared
    for context in urls {
      var options: [UIApplication.OpenURLOptionsKey: Any] = [.openInPlace: context.options.openInPlace]
      options[.sourceApplication] = context.options.sourceApplication
      options[.annotation] = context.options.annotation
      _ = appDelegate.application(application, open: context.url, options: options)
    }
    for activity in activities {
      _ = appDelegate.application(application, continue: activity, restorationHandler: { _ in })
    }
    if let shortcut = connectionOptions.shortcutItem {
      super.windowScene(windowScene, performActionFor: shortcut, completionHandler: { _ in })
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let urls = URLContexts.filter { !AppSharePairingLink.matches($0.url) }
    if !urls.isEmpty {
      super.scene(scene, openURLContexts: urls)
    }
  }

  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if AppSharePairingLink.matches(userActivity.webpageURL) { return }
    super.scene(scene, continue: userActivity)
  }
`),
    );
  });
}

function applyMainActivity(contents, schemes) {
  const mainActivity = "class MainActivity : ReactActivity() {\n";
  const onCreate = "  override fun onCreate(savedInstanceState: Bundle?) {\n";
  return applyGeneratedCode(contents, (clean, block) => {
    if (!clean.includes("import android.content.Intent\n")) {
      clean = replaceOnce(
        clean,
        "import android.os.Bundle\n",
        "import android.os.Bundle\nimport android.content.Intent\n",
      );
    }
    clean = replaceOnce(
      clean,
      mainActivity,
      mainActivity +
        block(`  private val appSharePairingSchemes = setOf(${schemes.map((scheme) => JSON.stringify(scheme)).join(", ")})

  private fun isAppSharePairingLink(intent: Intent): Boolean {
    val url = intent.data ?: return false
    val host = url.host?.lowercase()
    return url.scheme?.lowercase() in appSharePairingSchemes &&
      (host == "network-pair" || host == "pair")
  }

  override fun onNewIntent(intent: Intent) {
    if (isAppSharePairingLink(intent)) return
    super.onNewIntent(intent)
  }
`),
    );
    return replaceOnce(
      clean,
      onCreate,
      onCreate +
        block(
          `    // Expo's onCreate listeners and RN's getInitialURL both read Activity.intent.
    if (intent?.let(::isAppSharePairingLink) == true) {
      setIntent(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER))
    }
`,
          "    ",
        ),
    );
  });
}

module.exports = function withAppSharePairingLinkRefusal(config) {
  const schemes = Array.isArray(config.scheme) ? config.scheme : [config.scheme];
  if (
    schemes.length === 0 ||
    schemes.some((scheme) => !["appshare", "appshare-dev", "appshare-preview"].includes(scheme))
  ) {
    throw new Error(`${plugin}: expected a configured AppShare URL scheme.`);
  }

  config = withAppDelegate(config, (next) => {
    if (next.modResults.language !== "swift") {
      throw new Error(`${plugin}: AppDelegate must be Swift.`);
    }
    next.modResults.contents = applyAppDelegate(next.modResults.contents, schemes);
    return next;
  });
  config = withDangerousMod(config, [
    "ios",
    async (next) => {
      const appDelegate = IOSConfig.Paths.getAppDelegateFilePath(next.modRequest.projectRoot);
      const sceneDelegate = path.join(path.dirname(appDelegate), "SceneDelegate.swift");
      const contents = await fs.readFile(sceneDelegate, "utf8");
      const updated = applySceneDelegate(contents);
      if (updated !== contents) {
        await fs.writeFile(sceneDelegate, updated);
      }
      return next;
    },
  ]);
  return withMainActivity(config, (next) => {
    if (next.modResults.language !== "kt") {
      throw new Error(`${plugin}: MainActivity must be Kotlin.`);
    }
    next.modResults.contents = applyMainActivity(next.modResults.contents, schemes);
    return next;
  });
};
