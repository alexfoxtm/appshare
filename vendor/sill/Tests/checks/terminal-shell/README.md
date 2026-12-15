# `terminal-shell`

The Mac Terminal's shell and what macOS privacy refuses it.

**Checks:** The shell the PTY runs: the owner's login shell (`getpwuid_r`'s `pw_shell`), then `SHELL`, then `/bin/zsh`; only an absolute path that is an executable file is taken, and the shell runs as `-l -i` so its login and interactive files are read. The TCC EPERM detector on the shell's output: the owner's `~/.zshrc:188: operation not permitted: ~/Downloads/…` line and bash's path-before form, split at every byte boundary; the path → Files & Folders or Full Disk Access mapping (the three home folders and volumes against guarded home data and unknown paths); a line cut by a chunk boundary waits instead of mapping a prefix; an ordinary "permission denied" gives no hint; and the exact System Settings anchors the hint opens.

**Compiles:** All of `Sources/StreamProtocol` (for `MacTerminal.AccessHintDetector`), `Sources/SillHost/MacTerminalShell.swift` and `Sources/SillMenuBar/{PermissionChecklist,RemovableVolumesAccess}.swift`, as one module by `../module.py`.

Not proved here, needing a Mac and its person: that a real TCC refusal of a guarded folder appears in a spawned shell's output (with AppShare not allowed in Files & Folders, and a profile line reading e.g. `~/Downloads`), that granting the pane lets the same shell read it, and that the menu's row opens System Settings on the exact pane while a Terminal session is live.
