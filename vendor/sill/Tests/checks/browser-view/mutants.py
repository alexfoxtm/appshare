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
    ("a padded setting is off", BW, 'guard let value = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty else { return nil }', 'guard let value = raw?.lowercased(), !value.isEmpty else { return nil }'),
    ("a mixed-case setting is off", BW, 'guard let value = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty else { return nil }', 'guard let value = raw?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }'),
    ("on listens nowhere", BW, 'case "1", "on", "yes", "true": return defaultPort', 'case "1", "on", "yes", "true": return nil'),
    ("a privileged port listens", BW, "guard let n = UInt16(value), n >= 1024 else { return nil }", "guard let n = UInt16(value), n >= 80 else { return nil }"),
    # The routes.
    ("the stream path served as the page", BW, 'case 2 where segments[1] == "stream": return .stream', 'case 2 where segments[1] == "stream": return .page'),
    ("the trailing slash served as the stream", BW, 'case 2 where segments[1].isEmpty: return .page', 'case 2 where segments[1].isEmpty: return .stream'),
    ("the bare token refused", BW, "case 1: return .page", "case 1: return .notFound"),
    ("a deeper path served", BW, "default: return .notFound", "default: return .page"),
    ("a query string kept", BW, 'if let q = target.firstIndex(of: "?") { target = target[..<q] }', ""),
    ("a POST taken", BW, 'guard parts[0] == "GET" else { return .badMethod }', 'guard parts[0] == "GET" || parts[0] == "POST" else { return .badMethod }'),
    ("any token matched", BW, "guard let first = segments.first, tokenMatches(first, token) else { return .notFound }", "guard let first = segments.first else { return .notFound }"),
    ("a token of another length matched", BW, "guard !b.isEmpty, a.count == b.count else { return false }", "guard !b.isEmpty else { return false }"),
    ("an empty token matched", BW, "guard !b.isEmpty, a.count == b.count else { return false }", "guard a.count == b.count else { return false }"),
    ("the token compared with AND", BW, "for i in 0..<a.count { diff |= a[i] ^ b[i] }", "for i in 0..<a.count { diff &= a[i] ^ b[i] }"),
    # The peers.
    ("loopback not local", BW, "a == 127 || a == 10", "a == 126 || a == 10"),
    ("10/8 not local", BW, "a == 127 || a == 10", "a == 127 || a == 11"),
    ("192.168 not local", BW, "(a == 192 && b == 168)", "(a == 192 && b == 169)"),
    ("172.31 not local", BW, "(a == 172 && (16...31).contains(b))", "(a == 172 && (16...30).contains(b))"),
    ("link-local IPv4 not local", BW, "|| (a == 169 && b == 254)", "|| (a == 169 && b == 253)"),
    ("::1 not local", BW, "if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }", "if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 2 { return true }"),
    ("fd12:: not local", BW, "if bytes[0] & 0xFE == 0xFC { return true }", "if bytes[0] == 0xFC { return true }"),
    ("fe80:: not local", BW, "return bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80", "return bytes[0] == 0xFE && bytes[1] & 0xC0 == 0xC0"),
    ("a mapped public address local", BW, "return isLocalPeer(Array(bytes[12..<16]))", "return true"),
    ("a mapped address read a byte off", BW, "return isLocalPeer(Array(bytes[12..<16]))", "return isLocalPeer(Array(bytes[11..<15]))"),
    ("any length local", BW, "        default:\n            return false", "        default:\n            return true"),
    # The SPS, codec string and hvcC.
    ("the NAL type not shifted", BW, "return (b >> 1) & 0x3F", "return b & 0x3F"),
    ("the coded size's fields swapped", BW, "guard let codedW = r.ue(), let codedH = r.ue(), let window = r.bits(1) else { return nil }", "guard let codedH = r.ue(), let codedW = r.ue(), let window = r.bits(1) else { return nil }"),
    ("the conformance window ignored", BW, "if window == 1 {", "if window == 0 {"),
    ("the conformance window added", BW, "let width = Int(codedW) - subW * (crop.l + crop.r)", "let width = Int(codedW) + subW * (crop.l + crop.r)"),
    ("the chroma width not halved", BW, "let subW = (effectiveChroma == 1 || effectiveChroma == 2) ? 2 : 1", "let subW = (effectiveChroma == 1 || effectiveChroma == 2) ? 1 : 2"),
    ("the vertical crop not doubled", BW, "let subH = effectiveChroma == 1 ? 2 : 1", "let subH = effectiveChroma == 1 ? 1 : 2"),
    ("the luma bit depth off by one", BW, "bitDepthLuma: UInt8(lumaMinus8 + 8)", "bitDepthLuma: UInt8(lumaMinus8 + 7)"),
    ("the constraint bytes read short", BW, "for _ in 0..<6 { guard let c = r.bits(8) else { return nil }; constraints.append(UInt8(c)) }", "for _ in 0..<5 { guard let c = r.bits(8) else { return nil }; constraints.append(UInt8(c)) }"),
    ("a ue off by one", BW, "return (1 << UInt64(zeros)) - 1 + rest", "return (1 << UInt64(zeros)) + rest"),
    ("the profile space masked to one bit", BW, 'let space = ["", "A", "B", "C"][Int(s.profileSpace & 3)]', 'let space = ["", "A", "B", "C"][Int(s.profileSpace & 1)]'),
    ("the tier letters swapped", BW, 's.tier == 1 ? "H" : "L"', 's.tier == 1 ? "L" : "H"'),
    ("the compatibility not reversed", BW, "reversed |= 1 << UInt32(31 - i)", "reversed |= 1 << UInt32(i)"),
    ("the constraint zeros kept", BW, "while bytes.last == 0 { bytes.removeLast() }", ""),
    ("hvcC length size 1", BW, "d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 3)", "d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 1)"),
    ("the hvcC layer count off by one", BW, "d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 3)", "d.append((s.maxSubLayersMinus1 & 7) << 3 | 3)"),
    ("the hvcC profile off by one", BW, "var d = Data([1, (s.profileSpace << 6) | (s.tier << 5) | s.profileIdc])", "var d = Data([1, (s.profileSpace << 6) | (s.tier << 5) | (s.profileIdc + 1)])"),
    ("the hvcC constraints dropped", BW, "d.append(contentsOf: s.constraints)", ""),
    ("the hvcC level off by one", BW, "d.append(s.levelIdc)", "d.append(s.levelIdc + 1)"),
    ("the hvcC chroma format dropped", BW, "d.append(0xFC | (s.chromaFormatIdc & 3))", "d.append(0xFC)"),
    ("the hvcC luma bit depth off by one", BW, "d.append(0xF8 | ((s.bitDepthLuma - 8) & 7))", "d.append(0xF8 | (((s.bitDepthLuma - 8) + 1) & 7))"),
    ("the hvcC arrays out of order", BW, "if byType[t] == nil { order.append(t) }", ""),
    ("the hvcC NAL header incomplete", BW, "d.append(0x80 | t)", "d.append(t)"),
    ("the hvcC NAL count off by one", BW, "bvPut16(&d, UInt16(nals.count))", "bvPut16(&d, UInt16(nals.count + 1))"),
    ("the hvcC NAL length off by one", BW, "for n in nals { bvPut16(&d, UInt16(n.count)); d.append(n) }", "for n in nals { bvPut16(&d, UInt16(n.count + 1)); d.append(n) }"),
    # The init segment.
    ("the SPS not found", BW, "ps.sets.first(where: { nalType($0) == 33 })", "ps.sets.first(where: { nalType($0) == 32 })"),
    ("the sample entry's width and height swapped", BW, "bvPut16(&entry, w); bvPut16(&entry, h)", "bvPut16(&entry, h); bvPut16(&entry, w)"),
    ("the sample entry without its hvcC name", BW, 'entry.append(box("hvcC", hvcC(info, sets: ps.sets)))', 'entry.append(box("hvcD", hvcC(info, sets: ps.sets)))'),
    ("44.1 kHz media timescale", BW, "u32s(0, 0, 90_000, 0)", "u32s(0, 0, 44_100, 0)"),
    ("the tkhd track off by one", BW, "var tkhd = u32s(0, 0, 1, 0, 0, 0, 0)", "var tkhd = u32s(0, 0, 2, 0, 0, 0, 0)"),
    ("the tkhd size not fixed point", BW, "tkhd.append(u32s(UInt32(w) << 16, UInt32(h) << 16))", "tkhd.append(u32s(UInt32(w) << 8, UInt32(h) << 8))"),
    ("the trex for another track", BW, 'fullBox("trex", 0, 0, u32s(1, 1, 0, 0, 0))', 'fullBox("trex", 0, 0, u32s(2, 1, 0, 0, 0))'),
    # The media segment.
    ("the sequence number off by one", BW, 'fullBox("mfhd", 0, 0, u32s(sequence))', 'fullBox("mfhd", 0, 0, u32s(sequence + 1))'),
    ("the decode time's halves swapped", BW, "bvPut32(&tfdt, UInt32(decodeTime >> 32)); bvPut32(&tfdt, UInt32(decodeTime & 0xFFFF_FFFF))", "bvPut32(&tfdt, UInt32(decodeTime & 0xFFFF_FFFF)); bvPut32(&tfdt, UInt32(decodeTime >> 32))"),
    ("the keyframe and delta flags swapped", BW, "let flags: UInt32 = keyframe ? 0x0200_0000 : 0x0101_0000", "let flags: UInt32 = keyframe ? 0x0101_0000 : 0x0200_0000"),
    ("the tfhd flags off", BW, 'fullBox("tfhd", 0, 0x020000, u32s(1))', 'fullBox("tfhd", 0, 0x010000, u32s(1))'),
    ("the tfhd track off by one", BW, 'fullBox("tfhd", 0, 0x020000, u32s(1))', 'fullBox("tfhd", 0, 0x020000, u32s(2))'),
    ("two samples in the trun", BW, "u32s(1, dataOffset, duration, UInt32(sample.count), flags)", "u32s(2, dataOffset, duration, UInt32(sample.count), flags)"),
    ("the sample duration off by one", BW, "u32s(1, dataOffset, duration, UInt32(sample.count), flags)", "u32s(1, dataOffset, duration + 1, UInt32(sample.count), flags)"),
    ("the sample size off by one", BW, "u32s(1, dataOffset, duration, UInt32(sample.count), flags)", "u32s(1, dataOffset, duration, UInt32(sample.count) + 1, flags)"),
    ("the data offset one short", BW, 'return moof(dataOffset: UInt32(size + 8)) + box("mdat", sample)', 'return moof(dataOffset: UInt32(size + 7)) + box("mdat", sample)'),
    # The samples.
    ("an empty unit normalized", BW, "guard [1, 2, 4].contains(nalLength), !au.isEmpty else { return nil }", "guard [1, 2, 4].contains(nalLength) else { return nil }"),
    ("an empty NAL normalized", BW, "guard n > 0, i + n <= bytes.count else { return nil }", "guard n >= 0, i + n <= bytes.count else { return nil }"),
    ("a length ending exactly at the end refused", BW, "guard n > 0, i + n <= bytes.count else { return nil }", "guard n > 0, i + n < bytes.count else { return nil }"),
    ("2-byte lengths dropped", BW, "else { bvPut32(&out, UInt32(n)); out.append(contentsOf: bytes[i..<(i + n)]) }", "else if nalLength == 1 { bvPut32(&out, UInt32(n)); out.append(contentsOf: bytes[i..<(i + n)]) }"),
    # The timeline and pacing.
    ("a burst lasting 1/60 s", BW, "min(max(timestamp - last, 1.0 / 120), 1.0 / 15)", "min(max(timestamp - last, 1.0 / 60), 1.0 / 15)"),
    ("a pause lasting 1/10 s", BW, "min(max(timestamp - last, 1.0 / 120), 1.0 / 15)", "min(max(timestamp - last, 1.0 / 120), 1.0 / 10)"),
    ("the timeline skipping a tick", BW, "nextDecode += UInt64(lastDuration)", "nextDecode += UInt64(lastDuration) + 1"),
    ("the sequence not advancing", BW, "sequence &+= 1", "sequence &+= 0"),
    ("pacing never waiting", BW, "var waitingForKeyframe = true", "var waitingForKeyframe = false"),
    ("pacing resuming without a keyframe", BW, "guard keyframe, unsent <= Self.resumeBelow else { return false }", "guard unsent <= Self.resumeBelow else { return false }"),
    ("pacing resuming above its bound", BW, "guard keyframe, unsent <= Self.resumeBelow else { return false }", "guard keyframe, unsent < Self.resumeBelow else { return false }"),
    ("pacing still waiting after a keyframe", BW, "waitingForKeyframe = false", "waitingForKeyframe = true"),
    ("pacing dropping one frame later", BW, "if unsent > Self.dropAbove { waitingForKeyframe = true; return false }", "if unsent > Self.dropAbove + 1 { waitingForKeyframe = true; return false }"),
    # The release.
    ("either gate admitting", BW, "static func stillAdmitted(withheld: Bool, scopedShare: Bool) -> Bool { !withheld && !scopedShare }", "static func stillAdmitted(withheld: Bool, scopedShare: Bool) -> Bool { !withheld || !scopedShare }"),
    ("a frame released without the gates", BW, "guard admits() else { return false }", "guard admits() || true else { return false }"),
    ("a frame released without send", BW, "            guard admits() else { return false }\n            send()", "            guard admits() else { return false }\n            if false { send() }"),
    # The records.
    ("the record length off by one", BW, "bvPut32(&d, UInt32(payload.count))", "bvPut32(&d, UInt32(payload.count) + 1)"),
    ("the init record's codec length off by one", BW, "var payload = Data([UInt8(name.count)])", "var payload = Data([UInt8(name.count) + 1])"),
    ("the init record without its segment", BW, "payload.append(segment)", ""),
    ("the init record as a media record", BW, "return record(recordInit, payload)", "return record(recordMedia, payload)"),
    ("the status record as a media record", BW, "record(recordStatus, Data(text.utf8))", "record(recordMedia, Data(text.utf8))"),
    ("the page cached", BW, '"Cache-Control: no-store"', '"Cache-Control: max-age=60"'),
    # The bytes.
    ("a box one byte short", BW, "bvPut32(&d, UInt32(8 + payload.count))", "bvPut32(&d, UInt32(7 + payload.count))"),
    ("the emulation prevention kept", BW, "if zeros >= 2 && b == 3 { zeros = 0; continue }", "if zeros >= 3 && b == 3 { zeros = 0; continue }"),
    ("the bit reader from the wrong end", BW, "let bit = (bytes[position >> 3] >> (7 - UInt8(position & 7))) & 1", "let bit = (bytes[position >> 3] >> UInt8(position & 7)) & 1"),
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
