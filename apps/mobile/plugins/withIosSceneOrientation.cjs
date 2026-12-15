const fs = require("node:fs/promises");
const path = require("node:path");
const { IOSConfig, withDangerousMod } = require("expo/config-plugins");

const anchor = "  // Extension point for config plugins.\n";
const method = `  #if canImport(UIKit, _version: 9127.0.84)
  @available(iOS 27.0, *)
  @objc(supportedInterfaceOrientationsForWindowScene:)
  func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
    guard let delegate = UIApplication.shared.delegate as? ExpoAppDelegate else { return .portrait }
    let ownWindow = window?.windowScene === windowScene ? window : nil
    return delegate.application(.shared, supportedInterfaceOrientationsFor: ownWindow)
  }
  #endif

`;

module.exports = function withIosSceneOrientation(config) {
  return withDangerousMod(config, [
    "ios",
    async (next) => {
      const appDelegate = IOSConfig.Paths.getAppDelegateFilePath(next.modRequest.projectRoot);
      const file = path.join(path.dirname(appDelegate), "SceneDelegate.swift");
      const contents = await fs.readFile(file, "utf8");
      if (contents.includes(method)) return next;
      if (
        !contents.includes("class SceneDelegate: ExpoAppSceneDelegate {") ||
        contents.split(anchor).length !== 2 ||
        contents.includes("supportedInterfaceOrientations")
      ) {
        throw new Error(
          "withIosSceneOrientation: unexpected SceneDelegate template or existing policy.",
        );
      }
      const source = contents.includes("import UIKit\n") ? contents : "import UIKit\n" + contents;
      await fs.writeFile(file, source.replace(anchor, method + anchor));
      return next;
    },
  ]);
};
