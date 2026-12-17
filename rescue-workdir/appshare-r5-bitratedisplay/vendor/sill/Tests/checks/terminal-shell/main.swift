import Foundation

// The Mac Terminal's shell choice and the TCC EPERM detector, with no PTY, TCC or device.

var failures = 0
func check(_ condition: Bool, _ name: String, line: UInt = #line) {
    if condition { print("ok - \(name)") }
    else { failures += 1; print("FAIL: \(name) (line \(line))") }
}

// MARK: Login shell: passwd, then SHELL, then zsh

let always = { (_: String) in true }
let never = { (_: String) in false }

check(MacTerminalShell.executable(passwd: "/bin/bash", environment: "/bin/fish", isExecutable: always) == "/bin/bash",
      "the passwd shell wins over SHELL")
check(MacTerminalShell.executable(passwd: nil, environment: "/opt/homebrew/bin/fish", isExecutable: always) == "/opt/homebrew/bin/fish",
      "SHELL is next when passwd has none")
check(MacTerminalShell.executable(passwd: nil, environment: nil, isExecutable: always) == "/bin/zsh",
      "zsh is the fallback")
check(MacTerminalShell.executable(passwd: "/gone", environment: "/bin/bash", isExecutable: { $0 != "/gone" }) == "/bin/bash",
      "a missing passwd shell falls through to SHELL")
check(MacTerminalShell.executable(passwd: "/gone", environment: "/also/gone", isExecutable: never) == "/bin/zsh",
      "two unusable shells fall back")
check(MacTerminalShell.executable(passwd: "bin/zsh", environment: "relative", isExecutable: always) == "/bin/zsh",
      "a relative path is never taken")
check(MacTerminalShell.executable(passwd: "", environment: "", isExecutable: always) == "/bin/zsh",
      "an empty path is never taken")

let bash = MacTerminalShell.resolve(passwd: "/bin/bash", environment: nil, isExecutable: always)
check(bash.executable == "/bin/bash" && bash.arguments == ["bash", "-l", "-i"],
      "the shell's own name, then login and interactive options")
check(MacTerminalShell.resolve(passwd: nil, environment: nil, isExecutable: always).arguments == ["zsh", "-l", "-i"],
      "the fallback runs as zsh -l -i")
let real = MacTerminalShell.resolve()
check(real.executable.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: real.executable),
      "this Mac resolves to an absolute, executable login shell")

// MARK: EPERM detection

typealias Detector = MacTerminal.AccessHintDetector

func chunks(_ text: String, cuts: [Int]) -> [String] {
    let bytes = Array(text.utf8)
    var pieces: [String] = []
    var start = 0
    for cut in cuts.sorted() + [bytes.count] where cut > start && cut <= bytes.count {
        pieces.append(String(decoding: bytes[start..<cut], as: UTF8.self))
        start = cut
    }
    return pieces
}

func hint(_ pieces: [String]) -> MacTerminal.AccessHint? {
    var detector = Detector()
    for piece in pieces {
        if let found = detector.feed(Data(piece.utf8)) { return found }
    }
    return nil
}

let owner = "~/.zshrc:188: operation not permitted: ~/Downloads/google-cloud-sdk/path.zsh.inc\n"
check(hint([owner]) == .init(setting: .filesAndFolders, path: "~/Downloads/google-cloud-sdk/path.zsh.inc"),
      "the owner's zsh line maps to Files & Folders")

// A read can split anywhere: every byte boundary still names the whole path.
var splitFailures = 0
for cut in 1..<owner.utf8.count where hint(chunks(owner, cuts: [cut])) != hint([owner]) {
    splitFailures += 1
}
check(splitFailures == 0, "every split of the line gives the same hint (\(splitFailures) differ)")

check(hint(["bash: /Users/me/Downloads/report.pdf: Operation not permitted\n"])
        == .init(setting: .filesAndFolders, path: "/Users/me/Downloads/report.pdf"),
      "bash names the path before the message")
check(hint(["zsh: operation not permitted\n"]) == .init(setting: .filesAndFolders, path: nil),
      "a message with no path keeps the common pane")
check(hint(["permission denied: /Users/me/Downloads/x\n"]) == nil,
      "an ordinary EACCES is not a privacy refusal")
check(hint(["~/.zshrc:5: operation not permitted: ~/Library/Application Support/x/y\n"])?.setting == .fullDiskAccess,
      "guarded home data outside the three folders maps to Full Disk Access")
check(hint(["cat: /Volumes/Backup/x: Operation not permitted\n"])?.setting == .filesAndFolders,
      "a volume maps to Files & Folders")
check(hint(["cat: /private/var/root/x: Operation not permitted\n"])?.setting == .fullDiskAccess,
      "an unknown absolute path maps to Full Disk Access")

check(Detector.setting(for: nil) == .filesAndFolders, "no path, the common pane")
for path in ["/Users/me/Downloads/a", "~/Downloads/a", "/Users/me/Desktop", "~/Documents", "/Volumes/USB"] {
    check(Detector.setting(for: path) == .filesAndFolders, "Files & Folders: \(path)")
}
for path in ["/Users/me/Library/a", "~/Library/Preferences/x", "~/Mail/x", "/private/etc/x"] {
    check(Detector.setting(for: path) == .fullDiskAccess, "Full Disk Access: \(path)")
}

// A path cut by the chunk boundary waits for the line's end instead of mapping a prefix.
var truncated = Detector()
check(truncated.feed(Data("operation not permitted: /Users/me/Down".utf8)) == nil,
      "a truncated line gives no hint yet")
check(truncated.feed(Data("loads/x\n".utf8)) == .init(setting: .filesAndFolders, path: "/Users/me/Downloads/x"),
      "the completed line names the whole path")

var once = Detector()
check(once.feed(Data(owner.utf8)) != nil, "the first line reports")
check(once.feed(Data("\n".utf8)) == nil, "and nothing after it repeats")

// MARK: The pane the hint opens

check(PermissionStep.filesAndFolders.settingsURL ==
        "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders",
      "Files & Folders' exact pane")
check(PermissionStep.fullDiskAccess.settingsURL ==
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
      "Full Disk Access' exact pane")
check(MacTerminal.AccessHint.Setting.filesAndFolders.rawValue == PermissionStep.filesAndFolders.rawValue
        && MacTerminal.AccessHint.Setting.fullDiskAccess.rawValue == PermissionStep.fullDiskAccess.rawValue,
      "the detector's setting and the app's pane share their anchors")

if failures > 0 { exit(1) }
print("terminal-shell: ok")
