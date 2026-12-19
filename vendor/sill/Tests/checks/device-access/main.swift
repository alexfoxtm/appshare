import Foundation

// DeviceAccess: pairing is the only permission (issue #488). Every feature passes for a paired
// device and fails for an unpaired one, and the production wiring keeps no per-feature switch of
// its own (file receive, Terminal, the microphone's trust, the microphone master switch).

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

// MARK: The rule, over every feature

// By case, so one the issue names cannot be dropped from the enum silently.
let expected: Set<String> = ["mirror", "shareOneWindow", "terminal", "fileReceive", "fileSend", "microphone", "input"]
check(Set(DeviceAccess.Feature.allCases.map(\.rawValue)) == expected,
      "every feature the issue names is covered: \(DeviceAccess.Feature.allCases.map(\.rawValue))")
for feature in DeviceAccess.Feature.allCases {
    check(DeviceAccess.allows(feature, paired: true), "a paired device passes \(feature.rawValue)")
    check(!DeviceAccess.allows(feature, paired: false), "an unpaired device fails \(feature.rawValue)")
}

// MARK: The production wiring

/// A source file, whitespace squeezed so a line break never hides a match.
func source(_ path: String) -> String {
    let raw = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    check(!raw.isEmpty, "read \(path)")
    return raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

let stream = source("Sources/SillHost/StreamCoordinator.swift")
for (feature, what) in [(".fileReceive", "Send Files"), (".fileSend", "the Mac's file send"), (".terminal", "Terminal")] {
    check(stream.contains("DeviceAccess.allows(\(feature), paired:"), "\(what) asks the pairing rule")
}
check(!stream.contains("allowFileReceive"), "no second file-receive switch is left in the host")

let settings = source("Sources/SillMenuBar/HostSettings.swift")
check(!settings.contains("allowMacTerminal"), "the Terminal switch is gone")
check(settings.contains("deviceMicrophone: true"), "the microphone is on for the app, with no switch")

let panes = source("Sources/SillMenuBar/SettingsPanes.swift")
check(!panes.contains("Allow Terminal on paired devices"), "the Terminal toggle is gone from Settings")
check(!panes.contains("Use device microphones"), "the microphone toggle is gone from Settings")
let devices = source("Sources/SillMenuBar/DevicesPane.swift")
check(!devices.contains("Allow sending files to this Mac"), "the file-receive toggle is gone from the Devices pane")

// A paired device is trusted for the microphone with no stored grant; an unpaired key is not.
let grant = source("Sources/SillHost/MicrophoneGrant.swift")
check(!grant.contains("microphoneGrant == true"), "the microphone trust no longer reads the stored grant")
check(grant.contains("return .granted") && grant.contains("return .notPaired"),
      "a pairing is granted, anything else refused")
let readers = source("Sources/SillHost/MicrophoneReaders.swift")
check(!readers.contains("grant == true"), "the phone's microphone decision no longer reads a grant")
check(readers.contains("guard paired else { return .notPaired } return .arm"),
      "pairing alone arms the phone's microphone")

// No copy sends a person to a switch that no longer exists.
let pairingWindow = source("Sources/SillMenuBar/PairDeviceWindow.swift")
check(!pairingWindow.contains("Terminal when enabled"), "pairing copy promises Terminal without a switch")
check(!devices.contains("Terminal when enabled"), "the Devices pane promises Terminal without a switch")
let shareWindow = source("Sources/SillMenuBar/ScopedShareWindow.swift")
check(!shareWindow.contains("Use device microphones in Settings"), "Share One Window's mic help names no removed switch")
check(!panes.contains("device microphones in Audio"), "the Permissions footer names no removed switch")
let microphone = source("Sources/StreamProtocol/MicrophonePolicy.swift")
check(!microphone.contains("Turn on Use device microphones"), "the device's microphone row names no removed switch")
let galaxy = source("../sill-android/app/src/main/kotlin/sill/android/MainActivity.kt")
check(!galaxy.contains("Use device microphones"), "the Galaxy viewer names no removed switch")
let shareExtension = source("iOSClient/ShareExtension/ShareViewController.swift")
check(!shareExtension.contains("allow this device to send files"), "the share extension names no removed file switch")

if failures == 0 {
    print("device-access: pairing is the only permission; every feature for a paired device, none otherwise.")
} else {
    exit(1)
}
