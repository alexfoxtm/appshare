// Checks RemovableVolumesAccess (Sources/SillMenuBar/RemovableVolumesAccess.swift): TCC's answer
// read as an access, the row's words, whether a received-files folder is on another disk, and the
// warning Received Files shows while Removable Volumes is refused (upstream Sill's #491 rule).
// Compiled alone with swiftc, build.sh.

import Foundation

typealias A = RemovableVolumesAccess
var checks = 0, failures = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL line \(line): \(what())") }
}
func same<T: Equatable>(_ got: T, _ want: T, _ what: String, line: Int = #line) {
    check(got == want, "\(what): got \(got), want \(want)", line: line)
}

// TCC's preflight: 0 allowed, 1 refused, 2 (or anything else) not yet asked; no preflight, no answer.
same(A.access(preflight: 0), .allowed, "preflight 0")
same(A.access(preflight: 1), .denied, "preflight 1")
same(A.access(preflight: 2), .notAsked, "preflight 2")
same(A.access(preflight: 3), .notAsked, "preflight 3")
same(A.access(preflight: -1), .notAsked, "preflight -1")
same(A.access(preflight: nil), .unknown, "no preflight")

// The row's words, in the form of Screen Recording's and Accessibility's.
same(A.title, "Removable Volumes", "title (Files & Folders' own name)")
same(A.openSettings, "Open System Settings…", "button")
same(A.notAsked, "Not asked yet", "not asked")
for (name, text) in [("title", A.title), ("explanation", A.explanation), ("button", A.openSettings),
                     ("not asked", A.notAsked), ("files", A.filesRefused)] {
    check(!text.contains("'") && !text.contains("\"") && !text.contains("..."), "\(name): typographic quotes and …")
}
check(A.explanation.contains("external drives") && A.explanation.contains("macOS asks"),
      "the explanation says what it is for and when macOS asks")

// A received-files folder on another disk: a path under /Volumes/, by the path alone.
check(A.onAnotherDisk("/Volumes/Stick/From iPad"), "a folder on a drive")
check(A.onAnotherDisk("/Volumes/Stick"), "a drive's top")
check(!A.onAnotherDisk("/Volumes/"), "/Volumes/ itself")
check(!A.onAnotherDisk("/Volumes"), "/Volumes itself")
check(!A.onAnotherDisk("/Users/alex/Downloads/AppShare"), "a folder in the home folder")
check(!A.onAnotherDisk("/VolumesX/Stick"), "a folder whose name starts as /Volumes does")
check(!A.onAnotherDisk("/Users/alex/Volumes/Stick"), "a Volumes folder inside the home folder")
check(!A.onAnotherDisk(nil), "the default folder (nil)")

// The warning: only while refused, and only for a folder on another disk.
let drive = "/Volumes/Stick/From iPad", home = "/Users/alex/Desktop/From iPad"
same(A.filesWarning(folderPath: drive, access: .denied),
     "If this folder is on an external drive, AppShare can’t save files there. Allow Removable Volumes in Settings › Permissions.",
     "refused, a folder on a drive")
for access in [A.Access.allowed, .notAsked, .unknown] {
    same(A.filesWarning(folderPath: drive, access: access), nil, "\(access), a folder on a drive")
}
for access in [A.Access.allowed, .denied, .notAsked, .unknown] {
    same(A.filesWarning(folderPath: home, access: access), nil, "\(access), a folder in the home folder")
    same(A.filesWarning(folderPath: nil, access: access), nil, "\(access), the default folder")
}
check(A.filesRefused.contains(A.title) && A.filesRefused.contains("Settings › Permissions"),
      "the warning names the row and where it is")

// A folder that is no longer there (or can no longer be written) is not shown as fine. The
// caller looks at the folder; the rule stays pure.
let missing = A.folderUnavailable
same(A.folderWarning(folderPath: home, access: .allowed, usable: false), missing, "a missing folder")
same(A.folderWarning(folderPath: drive, access: .denied, usable: false), missing, "a missing folder on a refused drive")
same(A.folderWarning(folderPath: home, access: .allowed, usable: true), nil, "a usable folder")
same(A.folderWarning(folderPath: drive, access: .denied, usable: true), A.filesRefused, "a usable drive folder while refused")
for access in [A.Access.allowed, .denied, .notAsked, .unknown] {
    same(A.folderWarning(folderPath: nil, access: access, usable: false), nil, "no folder (\(access))")
    same(A.folderWarning(folderPath: "", access: access, usable: false), nil, "an empty folder (\(access))")
}
check(missing.contains("Choose another folder") && !missing.contains("'") && !missing.contains("\""),
      "the missing-folder warning says what to do, typographically")

print(failures == 0 ? "ok   removable-volume-files: \(checks) checks" : "FAIL removable-volume-files: \(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
