# `device-access`

**Checks:** `DeviceAccess` (issue #488): pairing is the only permission, so every feature it names (Mirror, Share One Window, Terminal, file receive, file send, microphone and input) passes for a paired device and fails for an unpaired one; file receive, file send and Terminal ask the pairing rule in `StreamCoordinator`; and the host keeps no per-feature switch of its own or copy naming one.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one folder per mutant under `.build/checks/device-access/mutants/`, never the file itself) and requires this check to fail on every one.

**Compiles:** `Sources/SillHost/DeviceAccess.swift` as one module with `main.swift` (`module.txt`, `module.py`); the wiring checks read the host, Settings, Galaxy viewer and share-extension sources as text.
