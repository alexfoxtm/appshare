import Foundation

/// The provisioning-only Xcode project a renewal builds (TwinDesk's mac/ios-provision, generated here
/// so the app and the CLI share it and AppShare.app's Resources stay as signed). One empty iOS app
/// target, PRODUCT_BUNDLE_IDENTIFIER exactly the pinned bundle ID, the pinned team, automatic
/// signing, no capabilities and no entitlements file. It is not the iPad app: nothing it builds is
/// installed. The real Sill.xcodeproj is not on a Mac that runs AppShare.app.
public enum StubProject {
    public static let name = "AppShareProvision"
    public static let scheme = "AppShareProvision"

    /// Writes the project into `dir` and returns its .xcodeproj.
    @discardableResult
    public static func write(to dir: URL, pins: IPadRefreshPins) throws -> URL {
        let fm = FileManager.default
        let project = dir.appendingPathComponent("\(name).xcodeproj", isDirectory: true)
        let sources = dir.appendingPathComponent("App", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try fm.createDirectory(at: sources, withIntermediateDirectories: true)
        try Data(appSource.utf8).write(to: sources.appendingPathComponent("App.swift"))
        try Data(pbxproj(pins: pins).utf8).write(to: project.appendingPathComponent("project.pbxproj"))
        return project
    }

    public static let appSource = """
    import UIKit

    // Provisioning only (AppShare's iPad refresh): never installed, never run.
    @main
    final class App: UIResponder, UIApplicationDelegate {}

    """

    /// The project's build settings, the same in Debug and Release.
    public static func settings(pins: IPadRefreshPins) -> [(String, String)] {
        [("CODE_SIGN_STYLE", "Automatic"),
         ("DEVELOPMENT_TEAM", pins.team),
         ("GENERATE_INFOPLIST_FILE", "YES"),
         ("INFOPLIST_KEY_UILaunchScreen_Generation", "YES"),
         ("IPHONEOS_DEPLOYMENT_TARGET", "17.0"),
         ("PRODUCT_BUNDLE_IDENTIFIER", pins.bundleID),
         ("PRODUCT_NAME", name),
         ("SDKROOT", "iphoneos"),
         ("SWIFT_VERSION", "5.0"),
         ("TARGETED_DEVICE_FAMILY", "\"1,2\"")]
    }

    public static func pbxproj(pins: IPadRefreshPins) -> String {
        let target = settings(pins: pins).map { "\t\t\t\t\($0.0) = \($0.1);" }.joined(separator: "\n")
        func config(_ id: String, _ named: String, _ body: String) -> String {
            "\t\t\(id) /* \(named) */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n\(body)\n\t\t\t};\n\t\t\tname = \(named);\n\t\t};\n"
        }
        let projectSettings = "\t\t\t\tSDKROOT = iphoneos;"
        return """
        // !$*UTF8*$!
        {
        \tarchiveVersion = 1;
        \tclasses = {
        \t};
        \tobjectVersion = 56;
        \tobjects = {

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
        \t\t\t);
        \t\t\tpath = App;
        \t\t\tsourceTree = "<group>";
        \t\t};
        \t\tA50000000000000000000E03 /* Products */ = {
        \t\t\tisa = PBXGroup;
        \t\t\tchildren = (
        \t\t\t\tA50000000000000000000F02 /* \(name).app */,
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
        \t\t\t);
        \t\t\tbuildRules = (
        \t\t\t);
        \t\t\tdependencies = (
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
