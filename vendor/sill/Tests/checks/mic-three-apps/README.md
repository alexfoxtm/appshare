# `mic-three-apps`

**Checks:** the design's three-app acceptance (design v2.1, "Three-app acceptance"): three fake readers at once on one AppShare Microphone device, through the real temporary default-input route (`Sources/SillHost/MicrophoneRoute.swift`) and a reference model of the pass-through (`Tests/checks/mic-three-apps/model.swift`) - one reader following the Mac's default input, one pinned to AppShare Microphone, and one already running before the arm; every one hears the arm and the restore live, the device keeps its object, stream and UID with no restart and no reader restart, no reader drops a gap longer than one 10 ms packet, and the device never carries its own output back in. The model stands in for the pass-through device until it lands; the check's mutants prove each assertion catches its named failure.

**Compiles:** `Sources/SillHost/MicrophoneRoute.swift`, `Tests/checks/mic-three-apps/model.swift`
