import Foundation

/// The provisioning-only Xcode project a renewal builds (TwinDesk's mac/ios-provision, generated here
/// so the app and the CLI share it and AppShare.app's Resources stay as signed). An empty iOS app
/// and, for a complete package, its Share extension use the pinned bundle IDs, the pinned team, automatic
/// signing, no capabilities and no entitlements file. It is not the iPad app: nothing it builds is
/// installed. The real Sill.xcodeproj is not on a Mac that runs AppShare.app.
public enum StubProject {
    public static let name = "AppShareProvision"
    public static let scheme = "AppShareProvision"

    /// Writes the project into `dir` and returns its .xcodeproj.
    @discardableResult
    public static func write(to dir: URL, pins: IPadRefreshPins, includesShare: Bool = false) throws -> URL {
        let fm = FileManager.default
        let project = dir.appendingPathComponent("\(name).xcodeproj", isDirectory: true)
        let sources = dir.appendingPathComponent("App", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        try Data(appSource.utf8).write(to: sources.appendingPathComponent("App.swift"))
        if includesShare {
            let info: [String: Any] = ["NSExtension": [
                "NSExtensionPointIdentifier": "com.apple.share-services",
                "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).Share",
                "NSExtensionAttributes": ["NSExtensionActivationRule": "FALSEPREDICATE"]
            ]]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: sources.appendingPathComponent("Share-Info.plist"))
            try Data("import UIKit\nfinal class Share: UIViewController {}\n".utf8)
                .write(to: sources.appendingPathComponent("Share.swift"))
        }
        try Data(pbxproj(pins: pins, includesShare: includesShare).utf8).write(to: project.appendingPathComponent("project.pbxproj"))
        return project
    }

    public static let appSource = """
    import UIKit

    // Provisioning only (AppShare's iPad refresh): never installed, never run.
    @main
    final class App: UIResponder, UIApplicationDelegate {}

    """

    /// The project's build settings, the same in Debug and Release.
    public static func settings(pins: IPadRefreshPins, component: ProfileComponent = .app) -> [(String, String)] {
        let common = [("CODE_SIGN_STYLE", "Automatic"),
         ("DEVELOPMENT_TEAM", pins.team),
         ("GENERATE_INFOPLIST_FILE", "YES"),
         ("IPHONEOS_DEPLOYMENT_TARGET", "17.0"),
         ("PRODUCT_BUNDLE_IDENTIFIER", pins.bundleID(for: component)),
         ("SDKROOT", "iphoneos"),
         ("SWIFT_VERSION", "5.0"),
         ("TARGETED_DEVICE_FAMILY", "\"1,2\"")]
        if component == .app {
            return common + [("INFOPLIST_KEY_UILaunchScreen_Generation", "YES"), ("PRODUCT_NAME", name)]
        }
        return common + [("APPLICATION_EXTENSION_API_ONLY", "YES"), ("INFOPLIST_FILE", "App/Share-Info.plist"),
                         ("PRODUCT_NAME", "AppShareProvisionShare"), ("SKIP_INSTALL", "YES")]
    }

    public static func pbxproj(pins: IPadRefreshPins, includesShare: Bool = false) -> String {
        func settingsText(for component: ProfileComponent) -> String {
            settings(pins: pins, component: component).map { "\t\t\t\t\($0.0) = \($0.1);" }.joined(separator: "\n")
        }
        let target = settingsText(for: .app)
        func config(_ id: String, _ named: String, _ body: String) -> String {
            "\t\t\(id) /* \(named) */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n\(body)\n\t\t\t};\n\t\t\tname = \(named);\n\t\t};\n"
        }
        let projectSettings = "\t\t\t\tSDKROOT = iphoneos;\n\t\t\t\tCURRENT_PROJECT_VERSION = 1;\n\t\t\t\tMARKETING_VERSION = 1.0;"
        let shareTarget = "A50000000000000000000A02"
        let shareSource = "A50000000000000000000F03"
        let shareProduct = "A50000000000000000000F04"
        let shareEmbed = "A50000000000000000000D04"
        let shareDependency = "A50000000000000000000D05"
        let shareObjects: String
        if includesShare {
            let shareSettings = settingsText(for: .shareExtension)
            shareObjects = """
            \t\t\(shareSource) = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Share.swift; sourceTree = "<group>"; };
            \t\t\(shareProduct) = {isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = AppShareProvisionShare.appex; sourceTree = BUILT_PRODUCTS_DIR; };
            \t\tA50000000000000000000B02 = {isa = PBXBuildFile; fileRef = \(shareSource); };
            \t\tA50000000000000000000B03 = {isa = PBXBuildFile; fileRef = \(shareProduct); settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };
            \t\tA50000000000000000000D06 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A50000000000000000000B02, ); runOnlyForDeploymentPostprocessing = 0; };
            \t\t\(shareEmbed) = {isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = (A50000000000000000000B03, ); runOnlyForDeploymentPostprocessing = 0; };
            \t\tA50000000000000000000D07 = {isa = PBXContainerItemProxy; containerPortal = A50000000000000000000C00; proxyType = 1; remoteGlobalIDString = \(shareTarget); remoteInfo = AppShareProvisionShare; };
            \t\t\(shareDependency) = {isa = PBXTargetDependency; target = \(shareTarget); targetProxy = A50000000000000000000D07; };
            \t\t\(shareTarget) = {
            \t\t\tisa = PBXNativeTarget;
            \t\t\tbuildConfigurationList = A50000000000000000000B13;
            \t\t\tbuildPhases = (A50000000000000000000D06, );
            \t\t\tbuildRules = ();
            \t\t\tdependencies = ();
            \t\t\tname = AppShareProvisionShare;
            \t\t\tproductName = AppShareProvisionShare;
            \t\t\tproductReference = \(shareProduct);
            \t\t\tproductType = "com.apple.product-type.app-extension";
            \t\t};
            \t\tA50000000000000000000B13 = {
            \t\t\tisa = XCConfigurationList;
            \t\t\tbuildConfigurations = (A50000000000000000000C05, A50000000000000000000C06, );
            \t\t\tdefaultConfigurationIsVisible = 0;
            \t\t\tdefaultConfigurationName = Release;
            \t\t};
            \(config("A50000000000000000000C05", "Debug", shareSettings))\(config("A50000000000000000000C06", "Release", shareSettings))
            """
        } else {
            shareObjects = ""
        }
        return """
        // !$*UTF8*$!
        {
        \tarchiveVersion = 1;
        \tclasses = {
        \t};
        \tobjectVersion = 56;
        \tobjects = {

        \(shareObjects)
        /* Begin PBXBuildFile section */
        \t\tA50000000000000000000B01 /* App.swift in Sources */ = {isa = PBXBuildFile; fileRef = A50000000000000000000F01 /* App.swift */; };
        /* End PBXBuildFile section */

        /* Begin PBXFileReference section */
        \t\tA50000000000000000000F01 /* App.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = App.swift; sourceTree = "<group>"; };
        \t\tA50000000000000000000F02 /* \(name).app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = \(name).app; sourceTree = BUILT_PRODUCTS_DIR; };
        /* End PBXFileReference section */

        /* Begin PBXFrameworksBuildPhase section */
        \t\tA50000000000000000000D02 /* Frameworks */ = {
        \t\t\tisa = PBXFrameworksBuildPhase;
        \t\t\tbuildActionMask = 2147483647;
        \t\t\tfiles = (
        \t\t\t);
        \t\t\trunOnlyForDeploymentPostprocessing = 0;
        \t\t};
        /* End PBXFrameworksBuildPhase section */

        /* Begin PBXGroup section */
        \t\tA50000000000000000000E01 = {
        \t\t\tisa = PBXGroup;
        \t\t\tchildren = (
        \t\t\t\tA50000000000000000000E02 /* App */,
        \t\t\t\tA50000000000000000000E03 /* Products */,
        \t\t\t);
        \t\t\tsourceTree = "<group>";
        \t\t};
        \t\tA50000000000000000000E02 /* App */ = {
        \t\t\tisa = PBXGroup;
        \t\t\tchildren = (
        \t\t\t\tA50000000000000000000F01 /* App.swift */,
        \t\t\t\t\(includesShare ? shareSource + "," : "")
        \t\t\t);
        \t\t\tpath = App;
        \t\t\tsourceTree = "<group>";
        \t\t};
        \t\tA50000000000000000000E03 /* Products */ = {
        \t\t\tisa = PBXGroup;
        \t\t\tchildren = (
        \t\t\t\tA50000000000000000000F02 /* \(name).app */,
        \t\t\t\t\(includesShare ? shareProduct + "," : "")
        \t\t\t);
        \t\t\tname = Products;
        \t\t\tsourceTree = "<group>";
        \t\t};
        /* End PBXGroup section */

        /* Begin PBXNativeTarget section */
        \t\tA50000000000000000000A01 /* \(name) */ = {
        \t\t\tisa = PBXNativeTarget;
        \t\t\tbuildConfigurationList = A50000000000000000000B12 /* Build configuration list for PBXNativeTarget "\(name)" */;
        \t\t\tbuildPhases = (
        \t\t\t\tA50000000000000000000D01 /* Sources */,
        \t\t\t\tA50000000000000000000D02 /* Frameworks */,
        \t\t\t\tA50000000000000000000D03 /* Resources */,
        \t\t\t\t\(includesShare ? shareEmbed + "," : "")
        \t\t\t);
        \t\t\tbuildRules = (
        \t\t\t);
        \t\t\tdependencies = (
        \t\t\t\t\(includesShare ? shareDependency + "," : "")
        \t\t\t);
        \t\t\tname = \(name);
        \t\t\tproductName = \(name);
        \t\t\tproductReference = A50000000000000000000F02 /* \(name).app */;
        \t\t\tproductType = "com.apple.product-type.application";
        \t\t};
        /* End PBXNativeTarget section */

        /* Begin PBXProject section */
        \t\tA50000000000000000000C00 /* Project object */ = {
        \t\t\tisa = PBXProject;
        \t\t\tbuildConfigurationList = A50000000000000000000B11 /* Build configuration list for PBXProject "\(name)" */;
        \t\t\tcompatibilityVersion = "Xcode 14.0";
        \t\t\tdevelopmentRegion = en;
        \t\t\thasScannedForEncodings = 0;
        \t\t\tknownRegions = (
        \t\t\t\ten,
        \t\t\t\tBase,
        \t\t\t);
        \t\t\tmainGroup = A50000000000000000000E01;
        \t\t\tproductRefGroup = A50000000000000000000E03 /* Products */;
        \t\t\tprojectDirPath = "";
        \t\t\tprojectRoot = "";
        \t\t\ttargets = (
        \t\t\t\tA50000000000000000000A01 /* \(name) */,
        \t\t\t\t\(includesShare ? shareTarget + "," : "")
        \t\t\t);
        \t\t};
        /* End PBXProject section */

        /* Begin PBXResourcesBuildPhase section */
        \t\tA50000000000000000000D03 /* Resources */ = {
        \t\t\tisa = PBXResourcesBuildPhase;
        \t\t\tbuildActionMask = 2147483647;
        \t\t\tfiles = (
        \t\t\t);
        \t\t\trunOnlyForDeploymentPostprocessing = 0;
        \t\t};
        /* End PBXResourcesBuildPhase section */

        /* Begin PBXSourcesBuildPhase section */
        \t\tA50000000000000000000D01 /* Sources */ = {
        \t\t\tisa = PBXSourcesBuildPhase;
        \t\t\tbuildActionMask = 2147483647;
        \t\t\tfiles = (
        \t\t\t\tA50000000000000000000B01 /* App.swift in Sources */,
        \t\t\t);
        \t\t\trunOnlyForDeploymentPostprocessing = 0;
        \t\t};
        /* End PBXSourcesBuildPhase section */

        /* Begin XCBuildConfiguration section */
        \(config("A50000000000000000000C01", "Debug", projectSettings))\(config("A50000000000000000000C02", "Release", projectSettings))\(config("A50000000000000000000C03", "Debug", target))\(config("A50000000000000000000C04", "Release", target))/* End XCBuildConfiguration section */

        /* Begin XCConfigurationList section */
        \t\tA50000000000000000000B11 /* Build configuration list for PBXProject "\(name)" */ = {
        \t\t\tisa = XCConfigurationList;
        \t\t\tbuildConfigurations = (
        \t\t\t\tA50000000000000000000C01 /* Debug */,
        \t\t\t\tA50000000000000000000C02 /* Release */,
        \t\t\t);
        \t\t\tdefaultConfigurationIsVisible = 0;
        \t\t\tdefaultConfigurationName = Release;
        \t\t};
        \t\tA50000000000000000000B12 /* Build configuration list for PBXNativeTarget "\(name)" */ = {
        \t\t\tisa = XCConfigurationList;
        \t\t\tbuildConfigurations = (
        \t\t\t\tA50000000000000000000C03 /* Debug */,
        \t\t\t\tA50000000000000000000C04 /* Release */,
        \t\t\t);
        \t\t\tdefaultConfigurationIsVisible = 0;
        \t\t\tdefaultConfigurationName = Release;
        \t\t};
        /* End XCConfigurationList section */
        \t};
        \trootObject = A50000000000000000000C00 /* Project object */;
        }

        """
    }
}
