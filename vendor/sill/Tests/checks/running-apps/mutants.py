"""Mutants of RunningApps.swift and WindowPickerBroker.swift (#77): each changes the checked source in
one place, is compiled with the check and must make it fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
R = "Sources/SillHost/RunningApps.swift"
W = "Sources/SillHost/WindowPickerBroker.swift"
M = [
    # The app's rules (RunningApps.swift).
    ("the virtual machine service is not a service", R,
     'return id.hasPrefix("com.apple.appkit.xpc.") || id == "com.apple.virtualization.virtualmachine"',
     'return id.hasPrefix("com.apple.appkit.xpc.") || id == ""'),
    ("a service is listed", R,
     'guard app.pid != ownPID, !isService(bundleID: app.bundleID) else { return false }',
     'guard app.pid != ownPID else { return false }'),
    ("pid 0 is not an app with no process id", R,
     '} else if app.pid <= 0 {', '} else if app.pid < 0 {'),
    ("own bundle match ignored", R,
     'app.bundleID.lowercased() == ownBundleID.lowercased()',
     'app.bundleID.lowercased() != ownBundleID.lowercased()'),
    ("an accessory helper is listed", R,
     'return !regularIDs.contains { extends(app.bundleID, parent: $0) }', 'return true'),
    ("two pid -1 rows for a bundle", R,
     'return seenNoPID.insert(key).inserted', 'return true'),
    ("a window of the app itself is not taken", R,
     'if window.pid == app.pid { return true }', 'if false { return true }'),
    ("a folded helper keeps the app's launch", R,
     'let folded = window.pid != app.pid', 'let folded = false'),
    ("a titled off-screen window without an answer is dropped", R,
     'return intersectsDisplay ? .offscreen : nil', 'return nil'),
    ("a minimized off-screen window is not a minimized choice", R,
     'if minimizedCount > 0, otherSpace == 0 { return .minimized }',
     'if false, otherSpace == 0 { return .minimized }'),
    # The icon keys (WindowPickerBroker.swift).
    ("pid 0 uses the process icon key", W,
     'if source.pid > 0 { return .pid(source.pid) }',
     'if source.pid >= 0 { return .pid(source.pid) }'),
    ("a pid -1 app with no owner bundle has no icon key", W,
     'if source.pid == -1 {', 'if false {'),
]
sys.exit(0 if module.mutate("running-apps", M, sys.argv[1]) else 1)
