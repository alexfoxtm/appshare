// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AppShare",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "StreamProtocol", targets: ["StreamProtocol"]),
        .library(name: "ApprovalCore", targets: ["ApprovalCore"]),
        .executable(name: "ApprovalDaemon", targets: ["ApprovalDaemon"]),
        // The sound's code both apps share: AAC-ELD's encoder and decoder, the packetizer and the
        // playout. The iOS project links it beside StreamProtocol; SillHostCore depends on it.
        .library(name: "SillAudio", targets: ["SillAudio"]),
        .library(name: "AppShareNetwork", targets: ["AppShareNetwork"]),
        // The CLI keeps the product name SillHost, so `swift run -c release SillHost …` and
        // .build/release/SillHost are what they always were.
        .executable(name: "SillHost", targets: ["SillHostCLI"]),
        // Sill.app's executable. Scripts/make-app.sh wraps it into the bundle and signs it.
        .executable(name: "SillMenuBar", targets: ["SillMenuBar"]),
        // AppShare's on-demand sign-in verifier daemon (SMAppService.daemon), embedded by scripts/build-mac-app.sh at
        // Contents/Library/HelperTools. Sources/SignInVerifierCore says what it may do.
        .executable(name: "SignInVerifierHelper", targets: ["SignInVerifierHelper"]),
        // The iPad refresh's CLI (Settings › iPhone & iPad's evidence hook): built from the repository,
        // never bundled into AppShare.app. scripts/stage-ipad-app.sh runs its `verify`.
        .executable(name: "appshare-ipad-refresh", targets: ["IPadRefreshCLI"]),
        // No product for SillHostCore: the iOS project links this package and must never see it.
    ],
    targets: [
        .target(name: "StreamProtocol"),
        .target(name: "ApprovalCore"),
        .target(
            name: "ApprovalXPC",
            dependencies: [],
            path: "Sources",
            sources: [
                "ApprovalXPC/approval_xpc.c",
                "pam_appshare/approval_verify.c",
                "pam_appshare/approval_codec.c",
            ],
            publicHeadersPath: "ApprovalXPC/include",
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .executableTarget(name: "ApprovalDaemon", dependencies: ["ApprovalCore", "ApprovalXPC"]),
        // AudioToolbox and Foundation only, and nothing of the wire, so the checks and the sound's
        // harness compile its files as they are (Tests/checks/audio-*, Scripts/audio).
        .target(name: "SillAudio"),
        .binaryTarget(name: "CAppShareNetwork", path: ".appshare-network/CAppShareNetwork.xcframework"),
        .target(
            name: "AppShareNetwork",
            dependencies: ["CAppShareNetwork"],
            resources: [.copy("NetworkNotices.txt")],
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
            ]
        ),
        // The Mac host itself (capture, encode, network, input, virtual display), shared by the CLI
        // and the menu bar app; they reach it through `package` access. The folder keeps its old
        // name (Sources/SillHost) so the paths in the docs and the VirtualDisplayProbe symlink to
        // ../SillHost/VirtualDisplay.swift stay valid.
        // The sign-in verifier's contract and kernel proof (libproc, Security), shared by the host and the daemon.
        .target(name: "SignInVerifierCore"),
        .executableTarget(name: "SignInVerifierHelper", dependencies: ["SignInVerifierCore"]),
        .target(name: "ScopedKeyboardBridge", linkerSettings: [.linkedFramework("ApplicationServices", .when(platforms: [.macOS]))]),
        .target(name: "MacTerminalBridge"),
        .target(name: "SillHostCore", dependencies: ["StreamProtocol", "SillAudio", "SignInVerifierCore", "ScopedKeyboardBridge", "MacTerminalBridge", "ApprovalCore", "ApprovalXPC"], path: "Sources/SillHost"),
        .testTarget(name: "FileUploadTransportTests", dependencies: ["SillHostCore", "StreamProtocol"],
                    path: "Tests/checks/file-upload/transport"),
        // The command-line host: flags, the run loop, the Terminal permission hint.
        .executableTarget(name: "SillHostCLI", dependencies: ["SillHostCore", "StreamProtocol"]),
        // Installing and refreshing AppShare for iPad from this Mac with the developer certificate
        // (Foundation, CryptoKit and Security only): the stored build, the profile renewal, signing,
        // the install and the scheduler, shared by Settings › iPhone & iPad and its CLI.
        .target(name: "IPadRefresh"),
        .executableTarget(name: "IPadRefreshCLI", dependencies: ["IPadRefresh"]),
        // The menu bar app: status item, Settings and Log windows (AppKit lifecycle, SwiftUI panes).
        .executableTarget(name: "SillMenuBar", dependencies: ["SillHostCore", "StreamProtocol", "AppShareNetwork", "IPadRefresh", "ApprovalCore", "AppShareKit"]),
        .target(name: "AppShareKit", dependencies: ["StreamProtocol"], path: "iOSClient/Kit"),
        .testTarget(name: "AppShareKitTests", dependencies: ["AppShareKit", "StreamProtocol"],
                    path: "Tests/ui-kit"),
        .testTarget(name: "MacPermissionsTests", dependencies: ["SillMenuBar", "SillHostCore"],
                    path: "Tests/checks/mac-permissions"),
        // Milestone 3 spike: virtual display + window move + capture. Its VirtualDisplay.swift
        // is a symlink to the host's copy. Not shipped.
        .executableTarget(name: "CaptureProbe"),
        .executableTarget(name: "VirtualDisplayProbe"),
    ]
)
