"""Mutants of the browser view's wire (BrowserViewWire.swift): each copies the checked sources, applies one
mutation, compiles it with the check and expects it to fail.
usage: mutants.py WORKTREE"""
import os, shutil, subprocess, sys, tempfile
WT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
BW = "BrowserViewWire.swift"
MUTANTS = [
    # The setting.
    ("0, off, no and false listen", BW, 'case "0", "off", "no", "false": return nil', 'case "0", "off", "no", "false": return defaultPort'),
    ("a privileged port listens", BW, "guard let n = UInt16(value), n >= 1024 else { return nil }", "guard let n = UInt16(value), n >= 80 else { return nil }"),
    # The routes.
    ("the stream path served as the page", BW, 'case 2 where segments[1] == "stream": return .stream', 'case 2 where segments[1] == "stream": return .page'),
    ("the trailing slash served as the stream", BW, 'case 2 where segments[1].isEmpty: return .page', 'case 2 where segments[1].isEmpty: return .stream'),
    ("a query string kept", BW, 'if let q = target.firstIndex(of: "?") { target = target[..<q] }', ""),
    ("a POST taken", BW, 'guard parts[0] == "GET" else { return .badMethod }', 'guard parts[0] == "GET" || parts[0] == "POST" else { return .badMethod }'),
    ("a token of another length matched", BW, "guard !b.isEmpty, a.count == b.count else { return false }", "guard !b.isEmpty else { return false }"),
    # The peers.
    ("172.31 not local", BW, "(a == 172 && (16...31).contains(b))", "(a == 172 && (16...30).contains(b))"),
    ("link-local IPv4 not local", BW, "|| (a == 169 && b == 254)", "|| (a == 169 && b == 253)"),
    ("::1 not local", BW, "if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }", "if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 2 { return true }"),
    ("fd12:: not local", BW, "if bytes[0] & 0xFE == 0xFC { return true }", "if bytes[0] == 0xFC { return true }"),
    ("fe80:: not local", BW, "return bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80", "return bytes[0] == 0xFE && bytes[1] & 0xC0 == 0xC0"),
    ("a mapped public address local", BW, "return isLocalPeer(Array(bytes[12..<16]))", "return true"),
    ("any length local", BW, "        default:\n            return false", "        default:\n            return true"),
    # The SPS, codec string and hvcC.
    ("the NAL type not shifted", BW, "return (b >> 1) & 0x3F", "return b & 0x3F"),
    ("the conformance window added", BW, "let width = Int(codedW) - subW * (crop.l + crop.r)", "let width = Int(codedW) + subW * (crop.l + crop.r)"),
    ("a ue off by one", BW, "return (1 << UInt64(zeros)) - 1 + rest", "return (1 << UInt64(zeros)) + rest"),
    ("the profile space masked to one bit", BW, 'let space = ["", "A", "B", "C"][Int(s.profileSpace & 3)]', 'let space = ["", "A", "B", "C"][Int(s.profileSpace & 1)]'),
    ("the tier letters swapped", BW, 's.tier == 1 ? "H" : "L"', 's.tier == 1 ? "L" : "H"'),
    ("the constraint zeros kept", BW, "while bytes.last == 0 { bytes.removeLast() }", ""),
    ("hvcC length size 1", BW, "d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 3)", "d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 1)"),
    ("hvcC arrays out of order", BW, "if byType[t] == nil { order.append(t) }", ""),
    # The init segment.
    ("the sample entry's width and height swapped", BW, "bvPut16(&entry, w); bvPut16(&entry, h)", "bvPut16(&entry, h); bvPut16(&entry, w)"),
    ("44.1 kHz media timescale", BW, "u32s(0, 0, 90_000, 0)", "u32s(0, 0, 44_100, 0)"),
    # The media segment.
    ("the decode time's halves swapped", BW, "bvPut32(&tfdt, UInt32(decodeTime >> 32)); bvPut32(&tfdt, UInt32(decodeTime & 0xFFFF_FFFF))", "bvPut32(&tfdt, UInt32(decodeTime & 0xFFFF_FFFF)); bvPut32(&tfdt, UInt32(decodeTime >> 32))"),
    ("the keyframe and delta flags swapped", BW, "let flags: UInt32 = keyframe ? 0x0200_0000 : 0x0101_0000", "let flags: UInt32 = keyframe ? 0x0101_0000 : 0x0200_0000"),
    ("the data offset one short", BW, 'return moof(dataOffset: UInt32(size + 8)) + box("mdat", sample)', 'return moof(dataOffset: UInt32(size + 7)) + box("mdat", sample)'),
    # The samples.
    ("a length ending exactly at the end refused", BW, "guard n > 0, i + n <= bytes.count else { return nil }", "guard n > 0, i + n < bytes.count else { return nil }"),
    # The timeline and pacing.
    ("a burst lasting 1/60 s", BW, "min(max(timestamp - last, 1.0 / 120), 1.0 / 15)", "min(max(timestamp - last, 1.0 / 60), 1.0 / 15)"),
    ("a pause lasting 1/10 s", BW, "min(max(timestamp - last, 1.0 / 120), 1.0 / 15)", "min(max(timestamp - last, 1.0 / 120), 1.0 / 10)"),
    ("the timeline skipping a tick", BW, "nextDecode += UInt64(lastDuration)", "nextDecode += UInt64(lastDuration) + 1"),
    ("pacing resuming without a keyframe", BW, "guard keyframe, unsent <= Self.resumeBelow else { return false }", "guard unsent <= Self.resumeBelow else { return false }"),
    ("pacing resuming above its bound", BW, "guard keyframe, unsent <= Self.resumeBelow else { return false }", "guard keyframe, unsent < Self.resumeBelow else { return false }"),
    ("pacing dropping one frame later", BW, "if unsent > Self.dropAbove { waitingForKeyframe = true; return false }", "if unsent > Self.dropAbove + 1 { waitingForKeyframe = true; return false }"),
    # The release.
    ("either gate admitting", BW, "static func stillAdmitted(withheld: Bool, scopedShare: Bool) -> Bool { !withheld && !scopedShare }", "static func stillAdmitted(withheld: Bool, scopedShare: Bool) -> Bool { !withheld || !scopedShare }"),
    ("a frame released without the gates", BW, "guard admits() else { return false }", "guard admits() || true else { return false }"),
    # The records.
    ("the record length off by one", BW, "bvPut32(&d, UInt32(payload.count))", "bvPut32(&d, UInt32(payload.count) + 1)"),
    ("the init record as a media record", BW, "return record(recordInit, payload)", "return record(recordMedia, payload)"),
    ("the status record as a media record", BW, "record(recordStatus, Data(text.utf8))", "record(recordMedia, Data(text.utf8))"),
    ("the page cached", BW, '"Cache-Control: no-store"', '"Cache-Control: max-age=60"'),
]
caught = 0
for name, file, old, new in MUTANTS:
    with tempfile.TemporaryDirectory() as t:
        host = os.path.join(t, "SillHost"); os.makedirs(host)
        shutil.copy(os.path.join(WT, "Sources/SillHost", BW), host)
        proto = os.path.join(t, "StreamProtocol"); shutil.copytree(os.path.join(WT, "Sources/StreamProtocol"), proto)
        path = os.path.join(host if file == BW else proto, file)
        text = open(path).read()
        if text.count(old) != 1:
            print(f"{name}: NOT APPLIED (pattern found {text.count(old)} times)"); continue
        open(path, "w").write(text.replace(old, new, 1))
        exe = os.path.join(t, "check")
        c = subprocess.run(["swiftc", "-O", os.path.join(host, BW), os.path.join(proto, "StreamMessage.swift"), os.path.join(HERE, "main.swift"), "-o", exe], capture_output=True, text=True)
        if c.returncode != 0:
            print(f"{name}: did not compile\n{c.stderr[:400]}"); continue
        try:
            r = subprocess.run([exe], capture_output=True, text=True, timeout=300)
            code, out = r.returncode, r.stdout
        except subprocess.TimeoutExpired:
            code, out = -1, "FAIL timed out"
        failed = [l for l in out.splitlines() if l.startswith("FAIL")]
        if code != 0:
            caught += 1
            print(f"{name}: caught ({failed[0][:100] if failed else f'exit status {code}'})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
