"""Each one-line mutant of MicrophoneReaders (demand bound to the granted app) and MicrophoneRoute (the share's
temporary default-input route) must fail the mic-route check.
usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import module

RD = "Sources/SillHost/MicrophoneReaders.swift"
RT = "Sources/SillHost/MicrophoneRoute.swift"
MK = "Sources/SillHost/MicrophoneKeeper.swift"
MUTANTS = [
    ("nothing bound hears everyone", RD, "        case .none:\n            return []", "        case .none:\n            return readers.map(\\.pid)"),
    ("a dead app still counts", RD, "if pid == app.pid { return facts.isAlive(pid) }", "if pid == app.pid { return true }"),
    ("any path counts", RD, "              exe.hasPrefix(root + \"/\"),", "              !exe.isEmpty,"),
    ("prefix without the slash", RD, "exe.hasPrefix(root + \"/\")", "exe.hasPrefix(root)"),
    ("no symlink or dot-dot resolution", RD, "resolvingSymlinksInPath().standardizedFileURL.path", "path"),
    ("any team counts", RD, "let appTeam = facts.teamID(app.pid), appTeam == team", "let _ = facts.teamID(app.pid)"),
    ("an unsigned app vouches", RD, "let appTeam = facts.teamID(app.pid), appTeam == team", "facts.teamID(app.pid) == nil || facts.teamID(app.pid) == team"),
    ("no ancestry needed", RD, "            if parent == app.pid { return true }", "            return true"),
    ("malformed entries kept", RD, "pid > 0 else { return nil }", "pid >= 0 else { return nil }"),
    ("route over a live call", RT, "        if system.isRunningSomewhere(previous) {\n", "        if false {\n"),
    ("journal after the switch", RT,
     "        guard journal.save(Record(previousUID: previous, routedAt: clock())) else {",
     "        _ = system.setDefaultInput(system.appShareUID)\n        guard journal.save(Record(previousUID: previous, routedAt: clock())) else {"),
    ("handoff takes back the user's choice", RT, "            yield()\n            return .userChose\n", "            yield()\n"),
    ("observe ignores the user's choice", RT, "        guard isRouted, let current = system.defaultInputUID(), current != system.appShareUID else { return }", "        guard isRouted, false else { return }"),
    ("observe skips a journalled restore", RT, "        if !isRouted, let record = journal.load() {", "        if false, let record = journal.load() {"),
    ("restore over the user's choice", RT, "        guard current == system.appShareUID else {\n            journal.clear()", "        guard true else {\n            journal.clear()"),
    ("no fallback", RT, "system.deviceExists(previous) ? previous : system.fallbackInputUID()", "Optional(previous)"),
    ("arm drops the failed restore's journal", RT,
     "            sessionPrevious = journal.load()?.previousUID\n            return .kept",
     "            sessionPrevious = nil\n            return .kept"),
    ("end drops the journalled retry", RT,
     "            guard !sessionArmed, let record = journal.load() else { return .nothing }\n            return restore(previous: record.previousUID)",
     "            return .nothing"),
    ("end retries under the button's hold", RT,
     "            guard !sessionArmed, let record = journal.load() else { return .nothing }",
     "            guard let record = journal.load() else { return .nothing }"),
    ("disarm drops the journalled retry", RT,
     "        guard case .idle = state, let record = journal.load() else { return .nothing }",
     "        guard case .idle = state, let record = Optional<Record>.none else { return .nothing }"),
    ("disarm takes the older route's input", RT,
     "        guard case .idle = state, let record = journal.load() else { return .nothing }",
     "        guard let record = journal.load() else { return .nothing }"),
    ("journal dropped with no target", RT, "            // Keep the journal so the next launch (or the device's return) can finish the job.\n            return .noTarget", "            journal.clear()\n            return .noTarget"),
    ("routable left on after restore", RT, "        journal.clear()\n        _ = system.setRoutable(false)\n        return .restored(target)", "        journal.clear()\n        return .restored(target)"),
    ("recover skips a journal", RT, "        guard let record = journal.load() else {", "        guard let record = Optional<Record>.none else {"),
    ("records itself as previous", RT, "guard let previous = system.defaultInputUID(), previous != system.appShareUID else {", "guard let previous = system.defaultInputUID() else {"),
    ("begin refuses a journalled leftover", RT, "        if system.defaultInputUID() == system.appShareUID, let record = journal.load(),", "        if false, let record = journal.load(),"),
    ("route work on the caller's thread", RT, "queue.async(execute: work)", "queue.sync(execute: work)"),
    ("the main actor's copy is never updated", RT,
     "published.withLock { $0 = Published(routed: routed, holdsInput: holds, beat: now) }", "published.withLock { _ in }"),
    ("keeper acts for a reused pid", MK, "            guard now == nil else {", "            guard now == nil || now != host.start else {"),
    ("keeper restores with no journal", MK,
     "            guard journalPresent() else { finished = true; return .leave }",
     "            guard true else { finished = true; return .leave }"),
    ("keeper restores beside another host", MK,
     "            guard !otherHostRunning() else { finished = true; return .leave }",
     "            guard true else { finished = true; return .leave }"),
    ("keeper restores twice", MK, "            guard !finished else { return .leave }\n", ""),
    ("keeper restores for a reused pid's exit", MK,
     "            guard !hostPIDReused else { finished = true; return .leave }",
     "            guard true else { finished = true; return .leave }"),
]
module.mutate("mic-route", MUTANTS, sys.argv[1] if len(sys.argv) > 1 else os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
