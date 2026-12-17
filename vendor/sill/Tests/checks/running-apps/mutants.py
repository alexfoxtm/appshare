"""RunningApps mutants (Sources/SillHost/RunningApps.swift): each changes the rule in one place, must compile and
make running-apps/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/RunningApps.swift"
M = [
    # Services that are not apps.
    ("the open and save panel service is an app", F,
     'return id.hasPrefix("com.apple.appkit.xpc.") || id == "com.apple.virtualization.virtualmachine"',
     'return id == "com.apple.virtualization.virtualmachine"'),
    ("the virtual machine service is an app", F,
     'return id.hasPrefix("com.apple.appkit.xpc.") || id == "com.apple.virtualization.virtualmachine"',
     'return id.hasPrefix("com.apple.appkit.xpc.")'),
    # Which apps are listed.
    ("this process listed as an app", F,
     "guard app.pid != ownPID, !isService(bundleID: app.bundleID) else { return false }",
     "guard !isService(bundleID: app.bundleID) else { return false }"),
    ("pid 0 listed as an app with no process id", F,
     "            } else if app.pid <= 0 {\n                return false\n            }",
     "            } else if app.pid < 0 {\n                return false\n            }"),
    ("AppShare's own bundle matched by case only", F,
     "app.bundleID.lowercased() == ownBundleID.lowercased()", "app.bundleID == ownBundleID"),
    ("a scoped owner dropped", F, "return app.isRegular || app.isScopedOwner", "return app.isRegular"),
    ("an accessory helper kept", F,
     "            return !regularIDs.contains { extends(app.bundleID, parent: $0) }", "            return true"),
    ("a pid -1 entry's case kept", F, "            let key = app.bundleID.lowercased()",
     "            let key = app.bundleID"),
    ("a live process never drops the pid -1 entry", F, "if liveBundles.contains(key) { return false }",
     "if false { return false }"),
    ("one pid -1 row per bundle", F, "return seenNoPID.insert(key).inserted", "return true"),
    # The listed app a window belongs to.
    ("an empty listed bundle owns a dotted window", F,
     "return !base.isEmpty && (id == base || id.hasPrefix(base + \".\"))",
     "return id == base || id.hasPrefix(base + \".\")"),
    ("the shortest listed bundle owns the window", F,
     "return matches.max(by: { $0.bundleID.count < $1.bundleID.count })?.bundleID",
     "return matches.max(by: { $0.bundleID.count > $1.bundleID.count })?.bundleID"),
    # The windows folded into an app.
    ("a window of another app folded in", F,
     "guard owner.lowercased() == key else { return false }", "guard true else { return false }"),
    ("a second copy of a bundle takes the helper", F, "return siblings.count == 1",
     "return siblings.count >= 1"),
    # A choice's identity.
    ("a helper window picked as its app", F, "let folded = window.pid != app.pid", "let folded = false"),
    ("a folded helper's row bundle is its own", F,
     "        return .init(pid: window.pid, launched: launched, bundleID: app.bundleID,\n                     ownerBundleID: ownerBundle, folded: true)",
     "        return .init(pid: window.pid, launched: launched, bundleID: ownerBundle,\n                     ownerBundleID: ownerBundle, folded: true)"),
    ("a folded helper's owner bundle lost", F,
     "                     ownerBundleID: ownerBundle, folded: true)",
     "                     ownerBundleID: nil, folded: true)"),
    # The rows for one snapshot.
    ("AppShare's own bundle not told to sources", F,
     "let rows = listed(apps: apps, ownPID: ownPID, ownBundleID: ownBundleID)",
     "let rows = listed(apps: apps, ownPID: ownPID)"),
    ("off-screen windows listed as on-screen choices", F,
     "choices = mine.filter(\\.isOnScreen).compactMap { window in", "choices = mine.compactMap { window in"),
    ("a changed launch identity still listed", F,
     "                    } else {\n                        continue\n                    }",
     "                    } else {\n                        states = [:]\n                    }"),
    ("an app row beside its window choices", F,
     "if choices.isEmpty, appChoice.allowsOwner(isRegular: app.isRegular) {",
     "if appChoice.allowsOwner(isRegular: app.isRegular) {"),
    ("a hidden app's row says it is not hidden", F,
     "let appChoice = WindowPickerBroker.Source.Kind.app(hidden: app.isHidden)",
     "let appChoice = WindowPickerBroker.Source.Kind.app(hidden: false)"),
    # One off-screen row's kind.
    ("an unverified off-screen window left out", F, "return intersectsDisplay ? .offscreen : nil", "return nil"),
    ("a detached window on another Space", F,
     "if minimizedCount == 0, otherSpace > 0, intersectsDisplay { return .offscreen }",
     "if minimizedCount == 0, otherSpace > 0 { return .offscreen }"),
    ("a minimized window on another Space", F,
     "            minimizedCount = offScreen\n            openCount = 0",
     "            minimizedCount = offScreen\n            openCount = offScreen"),
    ("an open window counted as minimized", F,
     "            minimizedCount = 0\n            openCount = onScreen + offScreen",
     "            minimizedCount = offScreen\n            openCount = onScreen + offScreen"),
]
sys.exit(0 if module.mutate("running-apps", M, sys.argv[1]) else 1)
