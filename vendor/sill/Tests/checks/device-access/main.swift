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

if failures == 0 {
    print("device-access: pairing is the only permission; every feature for a paired device, none otherwise.")
} else {
    exit(1)
}
