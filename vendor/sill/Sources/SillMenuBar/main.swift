import AppKit
import Carbon
import ServiceManagement
import SillHostCore

// Sill.app's executable (Scripts/make-app.sh wraps it into the signed bundle). The AppKit
// lifecycle, like the CLI's --virtual-display branch: NSApplication.run() is what lets this
// process see its virtual display's modes (VirtualDisplay.swift, "Event loop").

// Line-buffered stdout, so a run from Terminal reads live, as the CLI's does.
setvbuf(stdout, nil, _IOLBF, 0)
// A write to a closed pipe (stdout of a Terminal that went away) must not end the host.
signal(SIGPIPE, SIG_IGN)

if CommandLine.arguments.dropFirst().first == "--appshare-terminal-keeper" {
    exit(MainActor.assumeIsolated { MacTerminalKeeper.run() })
}

if CommandLine.arguments.dropFirst().first == "--appshare-microphone-keeper" {
    MicrophoneKeeper.run()
}

if let operation = CommandLine.arguments.dropFirst().first,
   operation == "--register-sign-in-verifier" || operation == "--sign-in-verifier-status" {
    MainActor.assumeIsolated {
        let item = SignInVerifierItem()
        guard item.available else {
            print("Run this command from /Applications/AppShare.app.")
            exit(EXIT_FAILURE)
        }
        let register = operation == "--register-sign-in-verifier"
        if register && !item.isOn { item.set(true) }
        switch item.status {
        case .enabled: print("AppShare sign-in verifier enabled.")
        case .requiresApproval: print("AppShare sign-in verifier waiting for administrator approval in Login Items & Extensions.")
        case .notRegistered: print("AppShare sign-in verifier unregistered.")
        case .notFound: print("macOS could not find the AppShare sign-in verifier.")
        @unknown default: print("macOS returned an unknown sign-in verifier status.")
        }
        exit(register && !item.isOn ? EXIT_FAILURE : EXIT_SUCCESS)
    }
}

if CommandLine.arguments.contains("--check-screen-sign-in") {
    ScreenSignInCheck().run()
}
let requestITermConsent = CommandLine.arguments.contains("--request-iterm-automation")
if requestITermConsent || CommandLine.arguments.contains("--check-iterm-automation") {
    guard AppIdentity.isAppShare(.current()) else {
        print("Run this command from AppShare.app.")
        exit(EXIT_FAILURE)
    }
    guard let status = ITermAutomation.permissionStatus(requestConsent: requestITermConsent) else {
        print("AppShare could not identify one running iTerm2 process.")
        exit(EXIT_FAILURE)
    }
    switch status {
    case noErr: print("AppShare Automation permission for iTerm2 is granted.")
    case OSStatus(errAEEventWouldRequireUserConsent): print("AppShare Automation permission for iTerm2 requires approval.")
    case OSStatus(errAEEventNotPermitted): print("AppShare Automation permission for iTerm2 is denied.")
    default: print("AppShare could not check iTerm2 Automation permission (\(status)).")
    }
    exit(status == noErr ? EXIT_SUCCESS : EXIT_FAILURE)
}

// Before anything prints: the host's lines go to the Log window's ring and the log file too.
HostLog.shared.configure(keepLines: 5_000, fileURL: DebugHooks.logFileURL)

// The CLI's self-tests work here too, so the app's own identity (its TCC grants, its hardened
// runtime) can be checked: `Sill.app/Contents/MacOS/Sill --virtual-display-selftest`.
if CommandLine.arguments.contains("--encoder-selftest") {
    EncoderSelfTest.run()
}
if let menuApp = MenuSelfTest.requested(in: CommandLine.arguments) {
    MenuSelfTest.run(app: menuApp)   // `Sill --menu-selftest[=APP]`: read-only, as the CLI's
}
// CoreGraphics must be initialized on the main thread before ScreenCaptureKit touches it.
_ = CGMainDisplayID()
if CommandLine.arguments.contains("--virtual-display-selftest") {
    VirtualDisplaySelfTest.run()
}

let app = NSApplication.shared
// The bundle says LSUIElement; the bare .build/release/SillMenuBar has no Info.plist to say it.
app.setActivationPolicy(.accessory)
// NSApplication.delegate is weak: a global keeps the delegate alive for the process.
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
MainActor.assumeIsolated { app.mainMenu = MainMenu.make() }
app.run()
