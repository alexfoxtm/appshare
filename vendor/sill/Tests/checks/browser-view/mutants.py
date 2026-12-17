"""BrowserViewWire mutants (Sources/SillHost/BrowserViewWire.swift): each changes the wire in one place, must
compile and make browser-view/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/BrowserViewWire.swift"
M = [
    # The setting.
    ("a privileged port taken", F, "n >= 1024", "n >= 80"),
    ("the setting's spaces kept", F, ".trimmingCharacters(in: .whitespaces).lowercased()", ".lowercased()"),
    ("on listens nowhere", F, 'case "1", "on", "yes", "true": return defaultPort', 'case "1", "on", "yes", "true": return nil'),
    # Routes and the token.
    ("a query string kept", F, '        if let q = target.firstIndex(of: "?") { target = target[..<q] }', ""),
    ("the page with a slash refused", F, "case 2 where segments[1].isEmpty: return .page", "case 2 where segments[1].isEmpty: return .notFound"),
    ("anything but GET is a bad request", F, 'guard parts[0] == "GET" else { return .badMethod }', 'guard parts[0] == "GET" else { return .badRequest }'),
    ("a token of another length matched", F, "guard !b.isEmpty, a.count == b.count else { return false }", "guard !b.isEmpty else { return false }"),
    ("a wrong token matched", F, "return diff == 0", "return diff != 0"),
    ("16 bytes of token", F, "(0..<32).map", "(0..<16).map"),
    ("the connection kept alive", F, '"Connection: close"', '"Connection: keep-alive"'),
    # Peers.
    ("172.32 is local", F, "(a == 172 && (16...31).contains(b))", "(a == 172 && (16...32).contains(b))"),
    ("169.253 is local", F, "(a == 169 && b == 254)", "(a == 169 && b == 253)"),
    ("192.169 is local", F, "(a == 192 && b == 168)", "(a == 192 && b == 169)"),
    ("::2 is local", F, "bytes[15] == 1 { return true }", "bytes[15] == 2 { return true }"),
    ("fd12:: is not local", F, "bytes[0] & 0xFE == 0xFC", "bytes[0] & 0xFE == 0xFD"),
    # Records.
    ("the record's length off by one", F, "bvPut32(&d, UInt32(payload.count))", "bvPut32(&d, UInt32(payload.count + 1))"),
    ("the init record's codec length off by one", F, "var payload = Data([UInt8(name.count)])", "var payload = Data([UInt8(name.count + 1)])"),
    # The SPS, codec string and hvcC.
    ("the conformance window's width ignored", F,
     "let subW = (effectiveChroma == 1 || effectiveChroma == 2) ? 2 : 1", "let subW = 1"),
    ("the tier's letter swapped", F, '\\(s.tier == 1 ? "H" : "L")', '\\(s.tier == 0 ? "H" : "L")'),
    ("hvcC's length size 2", F, "d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 3)", "d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 2)"),
    # The init segment.
    ("mdhd's timescale 90.001 kHz", F, "var mdhdBody = u32s(0, 0, 90_000, 0)", "var mdhdBody = u32s(0, 0, 90_001, 0)"),
    ("tkhd's width and height swapped", F, "tkhd.append(u32s(UInt32(w) << 16, UInt32(h) << 16))",
     "tkhd.append(u32s(UInt32(h) << 16, UInt32(w) << 16))"),
    ("trex's sample description 2", F, 'box("mvex", fullBox("trex", 0, 0, u32s(1, 1, 0, 0, 0)))',
     'box("mvex", fullBox("trex", 0, 0, u32s(1, 2, 0, 0, 0)))'),
    # The media segment.
    ("a delta sample marked non-dependent", F, "keyframe ? 0x0200_0000 : 0x0101_0000", "keyframe ? 0x0200_0000 : 0x0101_0001"),
    ("tfhd's default base not the moof", F, 'fullBox("tfhd", 0, 0x020000, u32s(1))', 'fullBox("tfhd", 0, 0x010000, u32s(1))'),
    ("the data offset at the mdat box", F, "return moof(dataOffset: UInt32(size + 8)) + box(\"mdat\", sample)",
     "return moof(dataOffset: UInt32(size)) + box(\"mdat\", sample)"),
    # Samples.
    ("an empty access unit accepted", F, "guard [1, 2, 4].contains(nalLength), !au.isEmpty else { return nil }",
     "guard [1, 2, 4].contains(nalLength) else { return nil }"),
    ("a converted NAL's length off by one", F, "bvPut32(&out, UInt32(n))", "bvPut32(&out, UInt32(n + 1))"),
    # The timeline.
    ("a burst lasting 1/60 s", F, "max(timestamp - last, 1.0 / 120)", "max(timestamp - last, 1.0 / 60)"),
    ("a pause lasting 1/30 s", F, "1.0 / 15)", "1.0 / 30)"),
    # Pacing.
    ("one byte under the drop kept", F, "if unsent > Self.dropAbove", "if unsent > Self.dropAbove + 1"),
    ("a keyframe at the resume line waits", F, "guard keyframe, unsent <= Self.resumeBelow else { return false }",
     "guard keyframe, unsent < Self.resumeBelow else { return false }"),
    ("the keyframe never clears the wait", F, "waitingForKeyframe = false", "waitingForKeyframe = true"),
    # Release.
    ("one gate admitting is enough", F, "!withheld && !scopedShare", "!withheld || !scopedShare"),
    ("a frame the gates no longer admit sent anyway", F, "guard admits() else { return false }", "guard admits() || true else { return false }"),
    # Bytes.
    ("an emulation prevention byte kept", F, "if zeros >= 2 && b == 3 { zeros = 0; continue }",
     "if zeros >= 3 && b == 3 { zeros = 0; continue }"),
]
sys.exit(0 if module.mutate("browser-view", M, sys.argv[1]) else 1)
