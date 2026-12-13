import Foundation

// Offline fixture for the Apple file-selection decision slice.
//
// Compiles the exact pure sources (no UIKit, no picker, no file I/O, no socket, no
// Keychain, no device) and drives one inert happy case and one rejection.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/file-selection-proof \
//     apps/mobile/modules/appshare-network/ios/FileSelection/AppShareFileSelectionPolicy.swift \
//     apps/mobile/modules/appshare-network/ios/FileSelection/AppShareFileSession.swift \
//     apps/mobile/modules/appshare-network/ios/FileSelectionProof/main.swift \
//   && /tmp/file-selection-proof
//
// Excluded from the pod on purpose: the podspec's `source_files = '*.swift'`
// glob is top-level only, so neither subdirectory joins the app build.

var failures = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: String = "") {
    if condition() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail)")
    }
}

let owner = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
let candidate = AppShareFileCandidate(isFileURL: true, isDirectory: false, isRegularFile: true,
                                      name: "notes.txt", byteCount: 12)

// Happy: one regular file under the live owner is accepted with only approved metadata.
let accepted = AppShareFileSelectionPolicy.decideSendSource(
    owner: owner, currentOwner: owner, candidates: [candidate])
check("one-current-file-accepted",
      accepted == .accept(AppShareFileMetadata(name: "notes.txt", byteCount: 12)),
      String(describing: accepted))

// Rejection: the same callback after the owner retired is stale and reports a safe code.
let stale = AppShareFileSelectionPolicy.decideSendSource(
    owner: owner, currentOwner: nil, candidates: [candidate])
check("stale-owner-refused", stale == .refuse(.notCurrent), String(describing: stale))

if failures == 0 {
    print("file selection proof: all checks passed")
} else {
    print("file selection proof: \(failures) failure(s)")
    exit(1)
}
