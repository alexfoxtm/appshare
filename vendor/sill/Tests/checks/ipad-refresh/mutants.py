"""Mutants of Sources/IPadRefresh: each changes one rule and must make the check fail."""
import os, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
S = lambda f: os.path.join(WT, "Sources/IPadRefresh", f)
CERTS, ENV = os.path.join(WT, ".build/checks/ipad-refresh/certs"), dict(os.environ)
M = [
    (S("Devices.swift"), "three install attempts", "for attempt in 1...2 {", "for attempt in 1...3 {"),
    (S("Devices.swift"), "retry on any error", "if !coreError { break }", ""),
    (S("Devices.swift"), "no lock check", "DeviceList.passcodeRequired(lock.1) == true {", "false {"),
    (S("Renewal.swift"), "no account check", "guard probe.hasAccount(team: pins.team) else {", "guard true else {"),
    (S("Renewal.swift"), "no identity check", "before.status == 0, Certificates.pinnedListed(before.out, pins: pins),", "before.status == 0,"),
    (S("Renewal.swift"), "a new identity ignored", "if identitiesAfter != identitiesBefore {", "if false {"),
    (S("Renewal.swift"), "a new profile not judged", "ProfileSelection.judge(newest, udid: udid, pins: pins, now: now()) == nil else {", "true else {"),
    (S("Renewal.swift"), "an old profile accepted as new", "!moved.contains(newest.uuid),", ""),
    (S("Renewal.swift"), "the backup kept", "            try? fm.removeItem(at: parkedDir)\n            log(\"[ipad-refresh] renewed", "            log(\"[ipad-refresh] renewed"),
    (S("Renewal.swift"), "device registration", "\"-allowProvisioningUpdates\", \"build\"]", "\"-allowProvisioningUpdates\", \"-allowProvisioningDeviceRegistration\", \"build\"]"),
    (S("Renewal.swift"), "No Accounts not Sign in", "let account = [\"no accounts\", ", "let account = ["),
    (S("Profiles.swift"), "wildcards allowed", "if p.applicationIdentifier?.contains(\"*\") == true { return .wildcard }", ""),
    (S("Profiles.swift"), "device not required", "guard p.devices.contains(udid.uppercased()) else { return .deviceMissing }", ""),
    (S("Profiles.swift"), "expired allowed", "guard p.expiration > now else { return .expired }", ""),
    (S("Scheduler.swift"), "no floor", "let expiry = min(floor ?? cachedExpiry, cachedExpiry)", "let expiry = cachedExpiry"),
    (S("Scheduler.swift"), "retry not held after success due", "if succeeded, let newExpiry, newExpiry.addingTimeInterval(-IPadRefreshRules.renewBefore) > now { return nil }", "if succeeded { return nil }"),
    (S("Scheduler.swift"), "retry earlier wins", "guard let retry = retryNotBefore, retry > arming.due else { return arming.due }", "guard let retry = retryNotBefore else { return arming.due }"),
    (S("Pins.swift"), "two days", "renewBefore: TimeInterval = 3 * 86_400", "renewBefore: TimeInterval = 2 * 86_400"),
    (S("Pins.swift"), "four entitlements", "\"get-task-allow\": true]", "\"get-task-allow\": true, \"aps-environment\": \"development\"]"),
    (S("Pins.swift"), "no OU in the requirement", " and certificate leaf[subject.OU] = \\\"\\(team)\\\"\"", "\""),
    (S("Signing.swift"), "ad hoc accepted", "if lines.contains(\"Signature=adhoc\") ||", "if false &&"),
]
caught = 0
for f, name, old, new in M:
    src = open(f).read()
    if old not in src: print(f"{name}: NOT APPLIED"); continue
    with tempfile.TemporaryDirectory() as t:
        mf = os.path.join(t, os.path.basename(f)); open(mf, "w").write(src.replace(old, new, 1))
        exe = os.path.join(t, "c")
        subprocess.run([os.path.join(HERE, "build.sh"), WT, exe, mf], capture_output=True, text=True)
        if not os.path.exists(exe): print(f"{name}: did not compile"); continue
        out = subprocess.run([exe], capture_output=True, text=True, env=ENV).stdout
        fl = [l for l in out.splitlines() if l.startswith("FAIL")]
        print(f"{name}: {'caught (' + str(len(fl)) + ' FAIL, first: ' + fl[0][5:90] + ')' if fl else 'NOT CAUGHT'}")
        caught += bool(fl)
print(f"mutants caught: {caught} of {len(M)}")
