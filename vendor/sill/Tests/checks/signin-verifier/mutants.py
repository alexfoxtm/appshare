"""Sign-in verifier mutants: each weakens one step of the proof and must make signin-verifier/main.swift fail.
usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
P = "Sources/SignInVerifierCore/LoopbackProof.swift"
C = "Sources/SignInVerifierCore/SignInVerifierContract.swift"
# Not mutated, as equivalent to a step that stays: the caller's and the server's path (RunningCode also requires the
# running code's main executable at that path), the source port being the server's (no TCP tuple splits one
# self-connected socket across two processes), the budget's own guard and the scan's per-descriptor deadline (the
# `left() > 0` and the scan's final deadline catch the same). They stay as defence in depth.
M = [
    ("caller's socket not required", P,
     "        guard ProcessRecord.loopbackSockets(pid: callerPID, localPort: localPort, remotePort: p.serverPort, deadline: deadline) == 1,\n              ",
     "        guard "),
    ("server's reverse row not required", P,
     ",\n              ProcessRecord.loopbackSockets(pid: serverPID, localPort: p.serverPort, remotePort: localPort, deadline: deadline) == 1\n        else",
     "\n        else"),
    ("at least one instead of exactly one", P,
     "remotePort: p.serverPort, deadline: deadline) == 1,", "remotePort: p.serverPort, deadline: deadline) ?? 0 >= 1,"),
    ("caller signature not checked", P, "              RunningCode.valid(pid: callerPID, requirement: p.callerRequirement, path: p.callerPath), left() > 0 else { return false }",
     "              left() > 0 else { return false }"),
    ("server signature not checked", P, "              RunningCode.valid(pid: serverPID, requirement: p.serverRequirement, path: p.serverPath), left() > 0 else { return false }",
     "              left() > 0 else { return false }"),
    ("server may be the caller", P, "serverPID > 1, serverPID != callerPID,", "serverPID > 1,"),
    ("server's daemon parentage ignored", P, "!p.serverIsRootDaemon || (server.ppid == 1 && server.uid == 0),", ""),
    ("remote port ignored", P, "                  UInt16(bigEndian: UInt16(truncatingIfNeeded: inet.insi_fport)) == remotePort,\n", ""),
    ("local port ignored", P, "                  UInt16(bigEndian: UInt16(truncatingIfNeeded: inet.insi_lport)) == localPort,\n", ""),
    ("no deadline at all in the scan", P, ["            guard Date() < deadline else { return nil }\n", "        return Date() < deadline ? matches : nil"],
     ["", "        return matches"]),
    ("descriptor cap ignored", P, "        guard count < capacity, count <= maxDescriptors else { return nil }\n", ""),
    ("running code's main executable ignored", P,
     "        return url.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path", "        _ = url; return true"),
    ("job domain not checked", P, "guard domain == \"system\", path ==", "guard path =="),
    ("job not required running", P, "program == SignInVerifierContract.screenSharingProgram, running, let pid, pid > 1",
     "program == SignInVerifierContract.screenSharingProgram, let pid, pid > 1"),
    ("nested pid read as the job's", P, "            guard raw.prefix(while: { $0 == \"\\t\" }).count == 1 else { continue }\n", ""),
    ("requirement identifier unchecked", C, "        guard valid(identifier), signer.team.count == 10", "        guard signer.team.count == 10"),
    ("requirement without the leaf pin", C, "            + \" and certificate leaf = H\\\"\\(signer.leafSHA1)\\\"\"\n", ""),
]
sys.exit(0 if module.mutate("signin-verifier", M, sys.argv[1]) else 1)
