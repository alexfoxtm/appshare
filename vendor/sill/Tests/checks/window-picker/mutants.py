"""Exercise the exact-window artwork writers' last checks, with no live connection."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

session = "Sources/SillHost/HostViewerModeSession.swift"
# Each writer's whole guard, so every anchor is unique: the two share every line but the last ones.
icon_guard = '''guard artworkViewer == viewer, !revoked, foreground, pendingBytes == 0,
                  artworkGeneration == generation, self.revision == revision,
                  let deadline = artworkDeadline, now < deadline, now >= nextArtwork,
                  chosenWindowID == nil, window?.phase == .pending, pendingSent,
                  let offer = window?.request, window?.choices?.contains(where: { $0.id == choice }) == true,
                  let payload = ExactWindowIcon.encode(offer: offer, choice: choice, png: png),
                  artworkBytes + payload.count <= ExactWindowIcon.maxTotalBytes,
                  sentIcons.insert(choice).inserted else { return }'''
still_guard = '''guard artworkViewer == viewer, !revoked, foreground, pendingBytes == 0,
                  artworkGeneration == generation, self.revision == revision,
                  let deadline = artworkDeadline, now < deadline, now >= nextArtwork,
                  chosenWindowID == nil, window?.phase == .pending, pendingSent,
                  let offer = window?.request, window?.choices?.contains(where: { $0.id == choice }) == true,
                  stillAsked.contains(choice),
                  let payload = ExactWindowStill.encode(offer: offer, choice: choice, jpeg: jpeg),
                  artworkBytes + payload.count <= ExactWindowIcon.maxTotalBytes,
                  sentStills.insert(choice).inserted else { return }'''
mutants = [
    ("wrong viewer", session, icon_guard, icon_guard.replace("artworkViewer == viewer, ", "")),
    ("outside frozen list", session, icon_guard,
     icon_guard.replace("window?.choices?.contains(where: { $0.id == choice }) == true,", "")),
    ("after pick", session, icon_guard, icon_guard.replace("chosenWindowID == nil, ", "")),
    ("revoked socket", session, icon_guard, icon_guard.replace("!revoked, ", "")),
    ("backlogged socket", session, icon_guard, icon_guard.replace("pendingBytes == 0,", "")),
    ("unpaced burst", session, icon_guard, icon_guard.replace("now >= nextArtwork,", "")),
    ("over budget", "Sources/StreamProtocol/Switcher.swift", "png.count <= maxPNGBytes, png.starts", "png.starts"),
    ("unbounded total", session, icon_guard,
     icon_guard.replace("artworkBytes + payload.count <= ExactWindowIcon.maxTotalBytes,", "")),
    ("still wrong viewer", session, still_guard, still_guard.replace("artworkViewer == viewer, ", "")),
    ("still unasked", session, still_guard, still_guard.replace("stillAsked.contains(choice),", "")),
    ("still after pick", session, still_guard, still_guard.replace("chosenWindowID == nil, ", "")),
    ("still under rate", session, still_guard, still_guard.replace("now >= nextArtwork,", "")),
    ("still over total", session, still_guard,
     still_guard.replace("artworkBytes + payload.count <= ExactWindowIcon.maxTotalBytes,", "")),
    ("still repeated", session, still_guard, still_guard.replace("sentStills.insert(choice).inserted", "true")),
    ("still png", "Sources/StreamProtocol/Switcher.swift",
     "jpeg.count <= maxJPEGBytes, jpeg.starts(with: [0xff, 0xd8, 0xff])", "jpeg.count <= maxJPEGBytes"),
    ("ambiguous name", "Sources/SillHost/WindowPickerBroker.swift",
     ", group.allSatisfy({ source($0.id) == owner })", ""),
    ("second device not asked", "Sources/SillHost/WindowPickerBroker.swift",
     "singleWindow && !terminalConsent && (shareElsewhere || (ownerElsewhere && !ownerIsMirror))",
     "!terminalConsent && (shareElsewhere || (ownerElsewhere && !ownerIsMirror))"),
    ("terminal refused", "Sources/SillHost/WindowPickerBroker.swift",
     "singleWindow && !terminalConsent && (shareElsewhere || (ownerElsewhere && !ownerIsMirror))",
     "singleWindow && (shareElsewhere || (ownerElsewhere && !ownerIsMirror))"),
    ("mirror owner refused", "Sources/SillHost/WindowPickerBroker.swift",
     "singleWindow && !terminalConsent && (shareElsewhere || (ownerElsewhere && !ownerIsMirror))",
     "singleWindow && !terminalConsent && (shareElsewhere || ownerElsewhere)"),
    ("only when both", "Sources/SillHost/WindowPickerBroker.swift",
     "singleWindow && !terminalConsent && (shareElsewhere || (ownerElsewhere && !ownerIsMirror))",
     "singleWindow && !terminalConsent && shareElsewhere && ownerElsewhere && !ownerIsMirror"),
]
sys.exit(not module.mutate("window-picker", mutants, sys.argv[1]))
