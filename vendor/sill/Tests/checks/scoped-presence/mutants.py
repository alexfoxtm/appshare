"""Mutants of the source-bound paths in scoped-presence: each changes one file the check reads and must make it fail.
usage: mutants.py WORKTREE"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

WT = sys.argv[1]
CHECK = "scoped-presence"
# The files the check reads as text at run time; the compiled module is CatalogWindows.swift.
READ = ["Sources/SillHost/ScopedShare.swift", "Sources/SillHost/ScopedPublication.swift",
        "Sources/SillHost/StreamCoordinator.swift",
        "Sources/SillHost/StreamServer.swift", "Sources/SillHost/HostViewerModeSession.swift",
        "Sources/SillHost/CatalogWindows.swift", "Sources/SillHost/DedicatedLinkPolicy.swift", "Sources/StreamProtocol/Switcher.swift",
        "Sources/StreamProtocol/ScopedDivider.swift", "Sources/StreamProtocol/StreamMessage.swift",
        "Sources/StreamProtocol/SharedWindowWait.swift",
        "Sources/StreamProtocol/Compatibility.swift", "Sources/StreamProtocol/MacTerminal.swift"]
MUTANTS = [
    ("lookup timeout leaks a permission diagnosis", "Sources/SillHost/StreamCoordinator.swift",
     "if failure?.stage == .captureDenied,", "if failure?.stage != .emptyCatalog,"),
    ("any failed screen start reports recording denied", "Sources/SillHost/StreamCoordinator.swift",
     "let denied = captureReadiness == .denied && current()", "let denied = current()"),
    ("pending control also blamed on Accessibility", "Sources/SillHost/StreamCoordinator.swift",
     "else if liveScope == nil, mirrorControlPending == nil, !session.hasPendingControls,", "else if liveScope == nil,"),
    ("skipped post-lookup Mirror authorization", "Sources/SillHost/StreamCoordinator.swift",
     "               offeredViewerModes(to: recipient.connection).contains(.mirror),", ""),
    ("an unpaired viewer receives a permission note", "Sources/SillHost/StreamServer.swift",
     "guard !client.evicted, client.route.encrypted, client.route.fingerprint != nil,", "guard !client.evicted,"),
    ("a moved window is reported closed", "Sources/SillHost/StreamCoordinator.swift",
     "presence == .closed ? .windowClosed : nil", "presence != nil ? .windowClosed : nil"),
    ("a hidden app is named as another Space", "Sources/SillHost/CatalogWindows.swift",
     "if appHidden { return .appHidden }", "if appHidden { return .otherSpace }"),
    ("the wait is reported again every look", "Sources/SillHost/StreamCoordinator.swift",
     "if case .reason = share.reportedWindowWait { return }", ""),
    ("a returning window is never reported back", "Sources/SillHost/StreamCoordinator.swift",
     "if presence.liveBounds != nil { self.reportWindowBack(share) }", ""),
    ("the wait bypasses its grant", "Sources/SillHost/StreamCoordinator.swift",
     "server.sendSharedWindowWait(message, to: share.connection, generation: share.publication.generation)",
     "server.send(message, to: share.connection)"),
    ("the wait ignores its grant", "Sources/SillHost/StreamServer.swift",
     "allowsWindowWait(to: id, generation: generation) == true", "true"),
    ("a dedicated link drops the window's wait", "Sources/SillHost/DedicatedLinkPolicy.swift",
     ".windowList, .captureGeometry, .sharedWindowWait, .pong, .tick",
     ".windowList, .captureGeometry, .pong, .tick"),
    ("the dedicated send stops using the policy", "Sources/SillHost/StreamServer.swift",
     "guard DedicatedLinkPolicy.admits(kind, terminalConsent: consent) else { return false }",
     "guard kind == .windowList else { return false }"),
    ("waiting cancels the connection", "Sources/SillHost/StreamServer.swift",
     """                case .waiting:
                    // Kept, not cancelled: no picture passes while the window is off screen or
                    // not yet judged, and the recovery asks for a fresh one when it returns.
                    return false""",
     """                case .waiting:
                    client.connection.cancel()
                    return false"""),
    ("ended treated as waiting", "Sources/SillHost/StreamServer.swift",
     """                case .ended:
                    client.connection.cancel()
                    return false""",
     """                case .ended:
                    return false"""),
    ("the list is refused while waiting", "Sources/SillHost/StreamServer.swift",
     "(client.viewerModes?.sourceStillLive(for: generation) ?? .ended) != .ended",
     "(client.viewerModes?.sourceStillLive(for: generation) ?? .ended) == .live"),
    ("waiting clears the session", "Sources/SillHost/HostViewerModeSession.swift",
     "if state == .ended {", "if state != .live {"),
    ("input stops the share while waiting", "Sources/SillHost/StreamCoordinator.swift",
     "if !CatalogWindows.keepsSelectedWindow(presence), !share.switchingSibling,",
     "if !share.switchingSibling,"),
    ("a recoverable single-window loss drops its grant", "Sources/SillHost/ScopedPublication.swift",
     "if !recoverable { value = nil; listening = nil }",
     "if !recoverable || value?.singleWindowID != nil { value = nil; listening = nil }"),
    ("a single window cannot bind again after a loss", "Sources/SillHost/ScopedPublication.swift",
     "if value?.singleWindowID != nil, captureEpoch != nil { return false }",
     "if value?.singleWindowID != nil, captureEpoch != nil || captureInterrupted { return false }"),
    ("a single-window loss retries a moved window", "Sources/SillHost/StreamCoordinator.swift",
     "if presence.liveBounds == share.frame {", "if presence.liveBounds != nil {"),
    ("a moved single window drops its device", "Sources/SillHost/StreamCoordinator.swift",
     "presence: presence, keepingConnection: true)", "presence: presence, keepingConnection: false)"),
    ("a returning single window that moved rebinds instead of retiring", "Sources/SillHost/StreamCoordinator.swift",
     "if pending != share.frame, share.publication.singleWindowID != nil {", "if pending != share.frame {"),
    ("a moved window is treated as an end", "Sources/SillHost/StreamCoordinator.swift",
     "case .live(let bounds): return bounds == frame ? .live : .waiting",
     "case .live(let bounds): return bounds == frame ? .live : .ended"),
    ("a moved frozen window is reset without its device", "Sources/SillHost/StreamCoordinator.swift",
     "retireMovedSingleWindow(share, presence: share.windowPresence())",
     "resetViewerMode(share.publication.recipient)"),
    ("the in-place restart refuses a single window", "Sources/SillHost/StreamCoordinator.swift",
     "guard current(), !share.backgroundPaused,\n              virtualDesktopGrant == nil, virtualDesktopAttempt == nil else { return false }",
     "guard current(), !share.backgroundPaused, share.publication.singleWindowID == nil,\n              virtualDesktopGrant == nil, virtualDesktopAttempt == nil else { return false }"),
    ("the exact-window watch requires a live grant", "Sources/SillHost/StreamCoordinator.swift",
     "active == share.source, publication.contains(generation) else { return nil }",
     "active == share.source, publication.grant != nil else { return nil }"),
    ("a returning exact window is left suspended", "Sources/SillHost/StreamCoordinator.swift",
     "_ = restartInterruptedScopedCapture(share)", "_ = share.captureEpoch"),
    ("retry exhaustion cancels the kept connection", "Sources/SillHost/StreamCoordinator.swift",
     "self.resetViewerMode(id, note: \"The Mac couldn’t restart screen capture. Choose the window again to retry.\",\n                                             keepingConnection: true)",
     "self.resetViewerMode(id, note: \"The Mac couldn’t restart screen capture. Choose the window again to retry.\",\n                                             keepingConnection: false)"),
    ("retry exhaustion never publishes the picker", "Sources/SillHost/StreamCoordinator.swift",
     "                    self.publishPicker(id)\n                }\n            } else if self.scopedShare == nil",
     "                }\n            } else if self.scopedShare == nil"),
    ("an app share takes the single-window retry reset", "Sources/SillHost/StreamCoordinator.swift",
     "if recovery.keepConnection {\n                    if share.publication.singleWindowID != nil {",
     "if recovery.keepConnection {\n                    if share.publication.singleWindowID == nil {"),
    ("an app share keeps the reconnecting note", "Sources/SillHost/StreamCoordinator.swift",
     "self.note(text, owner: .picker(id))",
     "self.note(\"Reconnecting the shared window…\", owner: .picker(id))"),
    ("an app share resets before the branch", "Sources/SillHost/StreamCoordinator.swift",
     "if recovery.keepConnection {\n                    if share.publication.singleWindowID != nil {",
     "if recovery.keepConnection {\n                    self.resetViewerMode(id)\n                    if share.publication.singleWindowID != nil {"),
    ("an app share's device note is never updated", "Sources/SillHost/StreamCoordinator.swift",
     "self.viewerModes[id]?.retryNote(text)", "_ = text"),
    ("the app note clears the selection", "Sources/SillHost/HostViewerModeSession.swift",
     "guard !dedicated else { return false }\n            let bounded = String(message.prefix(WindowPickerState.maxNote))\n            guard note != bounded else { return false }\n            note = bounded",
     "guard !dedicated else { return false }\n            let bounded = String(message.prefix(WindowPickerState.maxNote))\n            guard note != bounded else { return false }\n            selection = nil\n            note = bounded"),
    ("the app note is dropped", "Sources/SillHost/HostViewerModeSession.swift",
     "guard !dedicated else { return false }\n            let bounded = String(message.prefix(WindowPickerState.maxNote))\n            guard note != bounded else { return false }\n            note = bounded",
     "guard !dedicated else { return false }\n            let bounded = String(message.prefix(WindowPickerState.maxNote))\n            guard note != bounded else { return false }\n            _ = bounded"),
    ("single-window retry exhaustion forgets its saved note", "Sources/SillHost/StreamCoordinator.swift",
     "                        self.note(\"The Mac couldn’t restart screen capture. Choose the window again to retry.\",\n                                  owner: .picker(id))\n",
     ""),
    ("exhaustion keeps the one-flow mark", "Sources/SillHost/StreamCoordinator.swift",
     "keepingSingleWindowPicker: keepingConnection && single", "keepingSingleWindowPicker: false"),
    ("a kept picker stays dedicated", "Sources/SillHost/HostViewerModeSession.swift",
     "            if keepingSingleWindowPicker, singleWindow != nil {\n                dedicated = false",
     "            if keepingSingleWindowPicker, singleWindow != nil {\n                dedicated = true"),
    ("a plain reset also releases the socket", "Sources/SillHost/HostViewerModeSession.swift",
     "if keepingSingleWindowPicker, singleWindow != nil {", "if singleWindow != nil {"),
    ("the exhaustion note hides the second offer", "Sources/SillHost/HostViewerModeSession.swift",
     "&& (note == nil || singleWindowRetry) && modes.contains(.windows)",
     "&& note == nil && modes.contains(.windows)"),
    ("the exhaustion note refuses the offered list", "Sources/SillHost/HostViewerModeSession.swift",
     "state.note == nil || single.phase == .offered", "state.note == nil"),
    ("a recovery rebinds a moved single window", "Sources/SillHost/StreamCoordinator.swift",
     "guard share.publication.singleWindowID == nil else { return false }\n                    applyPlacedFrame(bounds, to: share)",
     "applyPlacedFrame(bounds, to: share)"),
    ("a dropped keyframe is counted as sent", "Sources/SillHost/StreamServer.swift",
     """            guard send(frame.bytes, to: client, isKeyframe: frame.format != nil,
                       frameAt: frame.encodedAt, indivisible: keyframeAllowance) else {
                requireFreshPicture(client)
                return
            }
            client.sentThisSecond += 1""",
     """            client.sentThisSecond += 1
            guard send(frame.bytes, to: client, isKeyframe: frame.format != nil,
                       frameAt: frame.encodedAt, indivisible: keyframeAllowance) else {
                requireFreshPicture(client)
                return
            }"""),
]


def main():
    with tempfile.TemporaryDirectory() as t:
        exe = os.path.join(t, "check")
        ok, log = module.build(CHECK, WT, exe)
        if not ok:
            print(log)
            return 2
        caught = 0
        for name, rel, old, new in MUTANTS:
            root = os.path.join(t, "root")
            shutil.rmtree(root, ignore_errors=True)
            for f in READ:
                os.makedirs(os.path.join(root, os.path.dirname(f)), exist_ok=True)
                shutil.copy(os.path.join(WT, f), os.path.join(root, f))
            path = os.path.join(root, rel)
            src = open(path).read()
            if src.count(old) != 1:
                print(f"NOT APPLIED {name}: pattern found {src.count(old)} times", flush=True)
                continue
            open(path, "w").write(src.replace(old, new))
            # Rebuild from the mutated root: the check compiles HostViewerModeSession.swift, so a
            # mutant there must reach the binary, not only the text the check reads.
            ok, log = module.build(CHECK, root, exe)
            if not ok:
                print(f"DOES NOT COMPILE {name}: {log[:400]}", flush=True)
                continue
            r = subprocess.run([exe], cwd=root, capture_output=True, text=True, timeout=300)
            failed = [l[5:] for l in r.stdout.splitlines() if l.startswith("FAIL")]
            hit = r.returncode != 0
            caught += hit
            print(f"{'caught' if hit else 'MISSED'} {name}: {len(failed)} failing"
                  f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
        print(f"{caught} of {len(MUTANTS)} mutants caught")
        return 0 if caught == len(MUTANTS) else 1


sys.exit(main())
