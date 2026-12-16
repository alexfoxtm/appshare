"""Exercise the exact-window icon writer's last checks, with no live connection."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

session = "Sources/SillHost/HostViewerModeSession.swift"
mutants = [
    ("wrong viewer", session, "iconViewer == viewer, ", ""),
    ("outside frozen list", session, "window?.choices?.contains(where: { $0.id == choice }) == true,", ""),
    ("after pick", session, "chosenWindowID == nil, window?.phase == .pending, pendingSent,",
     "window?.phase == .pending, pendingSent,"),
    ("revoked socket", session, "!revoked, foreground, pendingBytes", "foreground, pendingBytes"),
    ("backlogged socket", session, "pendingBytes == 0,", ""),
    ("unpaced burst", session, "now < deadline, now >= nextIcon,", "now < deadline,"),
    ("icons after invalidation", session, "iconDeadline.map { .now < $0 } == true && ", ""),
    ("icons on an old generation", session, " && iconGeneration == generation", ""),
    ("icons after a pick", session, " && chosenWindowID == nil", ""),
    ("over budget", "Sources/StreamProtocol/Switcher.swift", "png.count <= maxPNGBytes, png.starts", "png.starts"),
    ("unbounded total", session, "iconBytes + payload.count <= ExactWindowIcon.maxTotalBytes,", ""),
    ("ambiguous name", "Sources/SillHost/WindowPickerBroker.swift",
     ", group.allSatisfy({ source($0.id) == owner })", ""),
]
sys.exit(not module.mutate("window-picker", mutants, sys.argv[1]))
