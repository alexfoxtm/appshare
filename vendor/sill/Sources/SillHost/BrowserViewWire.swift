#if canImport(StreamProtocol)
import StreamProtocol
#endif
import Foundation

/// The browser view's pure parts (BrowserViewServer): which request gets what, which peers may ask,
/// and how the live HEVC stream that StreamServer already sends to devices becomes fragmented MP4 a
/// browser plays through Media Source Extensions. One way only: the page reads, it never sends input.
///
/// Why MSE and not WebCodecs: a page served over plain HTTP from a LAN address is not a secure
/// context, and browsers expose `VideoDecoder` only to secure contexts. MSE has no such rule, and
/// Safari (ManagedMediaSource on iPad) and Chrome on a Mac decode HEVC through it.
///
/// Records on the stream response, one after another: type(1) length(4, big endian) payload.
/// 1 = init segment: codecLength(1) codec (ASCII, e.g. "hvc1.1.6.L120.B0") then ftyp+moov.
/// 2 = media segment: moof+mdat, one sample. 3 = status: UTF-8 text for the page to show.
enum BrowserViewWire {
    static let recordInit: UInt8 = 1
    static let recordMedia: UInt8 = 2
    static let recordStatus: UInt8 = 3

    /// The port when no setting names one.
    static let defaultPort: UInt16 = 8737
    /// Browsers watching at once; a fifth gets 503.
    static let maxViewers = 4
    /// The request head the server reads before it gives up on a connection.
    static let maxRequestHead = 8 << 10

    // MARK: Setting

    /// `APPSHARE_BROWSER_VIEW`: unset, empty, "0", "off" or "no" is off; "1", "on" or "yes" listens on
    /// `defaultPort`; a number from 1024 to 65535 listens there. Anything else is off.
    static func port(fromSetting raw: String?) -> UInt16? {
        guard let value = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty else { return nil }
        switch value {
        case "0", "off", "no", "false": return nil
        case "1", "on", "yes", "true": return defaultPort
        default:
            guard let n = UInt16(value), n >= 1024 else { return nil }
            return n
        }
    }

    // MARK: HTTP

    enum Route: Equatable { case page, stream, notFound, badMethod, badRequest }

    /// The route of a request head (bytes up to and including the blank line). Only GET, and only
    /// `/<token>`, `/<token>/` (the page) and `/<token>/stream`; a query string is ignored.
    static func route(head: Data, token: String) -> Route {
        guard let end = head.range(of: Data("\r\n".utf8)),
              let line = String(data: head[head.startIndex..<end.lowerBound], encoding: .ascii) else { return .badRequest }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return .badRequest }
        guard parts[0] == "GET" else { return .badMethod }
        var target = parts[1]
        if let q = target.firstIndex(of: "?") { target = target[..<q] }
        guard target.hasPrefix("/") else { return .badRequest }
        let segments = target.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard let first = segments.first, tokenMatches(first, token) else { return .notFound }
        switch segments.count {
        case 1: return .page
        case 2 where segments[1].isEmpty: return .page
        case 2 where segments[1] == "stream": return .stream
        default: return .notFound
        }
    }

    /// Compares every byte of an equal-length candidate, so a wrong token takes as long whatever its prefix.
    static func tokenMatches(_ candidate: Substring, _ token: String) -> Bool {
        let a = Array(candidate.utf8), b = Array(token.utf8)
        guard !b.isEmpty, a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    /// 32 random bytes as 64 lowercase hex digits (the system generator is a CSPRNG on Apple platforms).
    static func makeToken() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    /// The headers every response carries: nothing cached, no referrer (the token is in the URL),
    /// never framed, no sniffing.
    static func responseHead(status: String, contentType: String?, contentLength: Int?, extra: [String] = []) -> Data {
        var lines = ["HTTP/1.1 \(status)", "Cache-Control: no-store", "Referrer-Policy: no-referrer",
                     "X-Content-Type-Options: nosniff", "X-Frame-Options: DENY", "Connection: close"]
        if let contentType { lines.append("Content-Type: \(contentType)") }
        if let contentLength { lines.append("Content-Length: \(contentLength)") }
        lines += extra
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    static let pageSecurityPolicy = "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; "
        + "style-src 'unsafe-inline'; connect-src 'self'; media-src blob:; base-uri 'none'; form-action 'none'"

    // MARK: Peers

    /// A peer on this Mac or its local network: loopback, RFC 1918, link-local, IPv6 unique local or
    /// link-local, and IPv4-mapped forms of those. Tailscale's 100.64/10 and public addresses are not.
    static func isLocalPeer(_ bytes: [UInt8]) -> Bool {
        switch bytes.count {
        case 4:
            let (a, b) = (bytes[0], bytes[1])
            return a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
                || (a == 169 && b == 254)
        case 16:
            if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }          // ::1
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {   // ::ffff:a.b.c.d
                return isLocalPeer(Array(bytes[12..<16]))
            }
            if bytes[0] & 0xFE == 0xFC { return true }                                              // fc00::/7
            return bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80                                      // fe80::/10
        default:
            return false
        }
    }

    // MARK: Records

    static func record(_ type: UInt8, _ payload: Data) -> Data {
        var d = Data(capacity: 5 + payload.count)
        d.append(type)
        bvPut32(&d, UInt32(payload.count))
        d.append(payload)
        return d
    }

    static func initRecord(codec: String, segment: Data) -> Data {
        let name = Data(codec.utf8.prefix(255))
        var payload = Data([UInt8(name.count)])
        payload.append(name)
        payload.append(segment)
        return record(recordInit, payload)
    }

    static func statusRecord(_ text: String) -> Data { record(recordStatus, Data(text.utf8)) }

    // MARK: HEVC

    struct SPSInfo: Equatable {
        var profileSpace: UInt8
        var tier: UInt8
        var profileIdc: UInt8
        var compatibility: UInt32
        var constraints: [UInt8]     // six bytes
        var levelIdc: UInt8
        var maxSubLayersMinus1: UInt8
        var chromaFormatIdc: UInt8
        var bitDepthLuma: UInt8
        var bitDepthChroma: UInt8
        var width: Int               // after the conformance window
        var height: Int
    }

    static func nalType(_ nal: Data) -> UInt8? {
        guard let b = nal.first else { return nil }
        return (b >> 1) & 0x3F
    }

    /// The fields of an HEVC sequence parameter set (NAL type 33) that the codec string, hvcC and the
    /// sample entry need. Nil for anything that is not a well-formed SPS of those fields.
    static func parseSPS(_ nal: Data) -> SPSInfo? {
        guard nal.count > 3, nalType(nal) == 33 else { return nil }
        var r = BitReader(unescaped(nal.dropFirst(2)))
        guard r.bits(4) != nil, let maxSub = r.bits(3), r.bits(1) != nil,
              let space = r.bits(2), let tier = r.bits(1), let profile = r.bits(5),
              let compat = r.bits(32) else { return nil }
        var constraints: [UInt8] = []
        for _ in 0..<6 { guard let c = r.bits(8) else { return nil }; constraints.append(UInt8(c)) }
        guard let level = r.bits(8) else { return nil }
        var profilePresent: [Bool] = [], levelPresent: [Bool] = []
        for _ in 0..<maxSub {
            guard let p = r.bits(1), let l = r.bits(1) else { return nil }
            profilePresent.append(p == 1); levelPresent.append(l == 1)
        }
        if maxSub > 0 { for _ in maxSub..<8 { guard r.bits(2) != nil else { return nil } } }
        for i in 0..<Int(maxSub) {
            if profilePresent[i] { guard r.skip(88) else { return nil } }
            if levelPresent[i] { guard r.skip(8) else { return nil } }
        }
        guard r.ue() != nil, let chroma = r.ue(), chroma <= 3 else { return nil }
        var separatePlanes = false
        if chroma == 3 { guard let s = r.bits(1) else { return nil }; separatePlanes = s == 1 }
        guard let codedW = r.ue(), let codedH = r.ue(), let window = r.bits(1) else { return nil }
        var crop = (l: 0, r: 0, t: 0, b: 0)
        if window == 1 {
            guard let l = r.ue(), let rr = r.ue(), let t = r.ue(), let b = r.ue() else { return nil }
            crop = (Int(l), Int(rr), Int(t), Int(b))
        }
        guard let lumaMinus8 = r.ue(), let chromaMinus8 = r.ue(), lumaMinus8 <= 8, chromaMinus8 <= 8 else { return nil }
        let effectiveChroma = separatePlanes ? 0 : chroma
        let subW = (effectiveChroma == 1 || effectiveChroma == 2) ? 2 : 1
        let subH = effectiveChroma == 1 ? 2 : 1
        let width = Int(codedW) - subW * (crop.l + crop.r)
        let height = Int(codedH) - subH * (crop.t + crop.b)
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { return nil }
        return SPSInfo(profileSpace: UInt8(space), tier: UInt8(tier), profileIdc: UInt8(profile),
                       compatibility: UInt32(compat), constraints: constraints, levelIdc: UInt8(level),
                       maxSubLayersMinus1: UInt8(maxSub), chromaFormatIdc: UInt8(chroma),
                       bitDepthLuma: UInt8(lumaMinus8 + 8), bitDepthChroma: UInt8(chromaMinus8 + 8),
                       width: width, height: height)
    }

    /// The RFC 6381 / ISO 14496-15 Annex E codec string, e.g. "hvc1.1.6.L120.B0".
    static func codecString(_ s: SPSInfo) -> String {
        let space = ["", "A", "B", "C"][Int(s.profileSpace & 3)]
        var reversed: UInt32 = 0
        for i in 0..<32 where s.compatibility & (1 << UInt32(i)) != 0 { reversed |= 1 << UInt32(31 - i) }
        var text = "hvc1.\(space)\(s.profileIdc).\(String(reversed, radix: 16, uppercase: true))."
            + "\(s.tier == 1 ? "H" : "L")\(s.levelIdc)"
        var bytes = s.constraints
        while bytes.last == 0 { bytes.removeLast() }
        for b in bytes { text += "." + String(b, radix: 16, uppercase: true) }
        return text
    }

    /// The HEVCDecoderConfigurationRecord for these parameter sets, with 4-byte NAL lengths, laid out
    /// as VideoToolbox writes its own (one array per NAL type, in the order the sets came).
    static func hvcC(_ s: SPSInfo, sets: [Data]) -> Data {
        var d = Data([1, (s.profileSpace << 6) | (s.tier << 5) | s.profileIdc])
        bvPut32(&d, s.compatibility)
        d.append(contentsOf: s.constraints)
        d.append(s.levelIdc)
        bvPut16(&d, 0xF000)                         // min_spatial_segmentation_idc 0
        d.append(0xFC)                              // parallelismType 0
        d.append(0xFC | (s.chromaFormatIdc & 3))
        d.append(0xF8 | ((s.bitDepthLuma - 8) & 7))
        d.append(0xF8 | ((s.bitDepthChroma - 8) & 7))
        bvPut16(&d, 0)                              // avgFrameRate unknown
        d.append(((s.maxSubLayersMinus1 + 1) & 7) << 3 | 3)   // constantFrameRate 0, lengthSizeMinusOne 3
        var order: [UInt8] = []
        var byType: [UInt8: [Data]] = [:]
        for set in sets {
            guard let t = nalType(set), set.count <= 0xFFFF else { continue }
            if byType[t] == nil { order.append(t) }
            byType[t, default: []].append(set)
        }
        d.append(UInt8(order.count))
        for t in order {
            let nals = byType[t] ?? []
            d.append(0x80 | t)
            bvPut16(&d, UInt16(nals.count))
            for n in nals { bvPut16(&d, UInt16(n.count)); d.append(n) }
        }
        return d
    }

    /// The codec string and init segment (ftyp + moov, one video track, timescale 90 kHz) for a
    /// device stream's parameter sets. Nil without a usable SPS.
    static func initSegment(_ ps: ParameterSets) -> (codec: String, segment: Data)? {
        guard let sps = ps.sets.first(where: { nalType($0) == 33 }), let info = parseSPS(sps) else { return nil }
        let w = UInt16(clamping: info.width), h = UInt16(clamping: info.height)

        var entry = Data(count: 6)                  // reserved
        bvPut16(&entry, 1)                          // data_reference_index
        entry.append(Data(count: 16))               // pre_defined, reserved, pre_defined[3]
        bvPut16(&entry, w); bvPut16(&entry, h)
        bvPut32(&entry, 0x0048_0000); bvPut32(&entry, 0x0048_0000)
        bvPut32(&entry, 0)
        bvPut16(&entry, 1)                          // frame_count
        entry.append(Data(count: 32))               // compressorname
        bvPut16(&entry, 0x0018)
        bvPut16(&entry, 0xFFFF)
        entry.append(box("hvcC", hvcC(info, sets: ps.sets)))

        let stbl = box("stbl", fullBox("stsd", 0, 0, u32s(1) + box("hvc1", entry))
                       + fullBox("stts", 0, 0, u32s(0)) + fullBox("stsc", 0, 0, u32s(0))
                       + fullBox("stsz", 0, 0, u32s(0, 0)) + fullBox("stco", 0, 0, u32s(0)))
        let minf = box("minf", fullBox("vmhd", 0, 1, Data(count: 8))
                       + box("dinf", fullBox("dref", 0, 0, u32s(1) + fullBox("url ", 0, 1, Data())))
                       + stbl)
        var hdlr = u32s(0); hdlr.append(Data("vide".utf8)); hdlr.append(u32s(0, 0, 0)); hdlr.append(Data("AppShare\0".utf8))
        var mdhdBody = u32s(0, 0, 90_000, 0); bvPut16(&mdhdBody, 0x55C4); bvPut16(&mdhdBody, 0)
        let mdia = box("mdia", fullBox("mdhd", 0, 0, mdhdBody) + fullBox("hdlr", 0, 0, hdlr) + minf)
        var tkhd = u32s(0, 0, 1, 0, 0, 0, 0); tkhd.append(Data(count: 8)); tkhd.append(matrix)
        tkhd.append(u32s(UInt32(w) << 16, UInt32(h) << 16))
        let trak = box("trak", fullBox("tkhd", 0, 3, tkhd) + mdia)
        var mvhd = u32s(0, 0, 1000, 0, 0x0001_0000); bvPut16(&mvhd, 0x0100); mvhd.append(Data(count: 10))
        mvhd.append(matrix); mvhd.append(Data(count: 24)); mvhd.append(u32s(2))
        let mvex = box("mvex", fullBox("trex", 0, 0, u32s(1, 1, 0, 0, 0)))
        var ftyp = Data("isom".utf8); ftyp.append(u32s(0x200)); ftyp.append(Data("isomiso5iso6mp41".utf8))
        return (codecString(info), box("ftyp", ftyp) + box("moov", fullBox("mvhd", 0, 0, mvhd) + trak + mvex))
    }

    /// moof + mdat for one sample. `sample` has 4-byte NAL lengths (normalizedSample).
    static func mediaSegment(sequence: UInt32, decodeTime: UInt64, duration: UInt32, keyframe: Bool, sample: Data) -> Data {
        func moof(dataOffset: UInt32) -> Data {
            var tfdt = Data(); bvPut32(&tfdt, UInt32(decodeTime >> 32)); bvPut32(&tfdt, UInt32(decodeTime & 0xFFFF_FFFF))
            let flags: UInt32 = keyframe ? 0x0200_0000 : 0x0101_0000
            let trun = fullBox("trun", 0, 0x000701, u32s(1, dataOffset, duration, UInt32(sample.count), flags))
            return box("moof", fullBox("mfhd", 0, 0, u32s(sequence))
                       + box("traf", fullBox("tfhd", 0, 0x020000, u32s(1)) + fullBox("tfdt", 1, 0, tfdt) + trun))
        }
        let size = moof(dataOffset: 0).count
        return moof(dataOffset: UInt32(size + 8)) + box("mdat", sample)
    }

    /// An access unit with `nalLength`-byte NAL lengths, rewritten with 4-byte lengths. Nil when a
    /// length runs past the end, a NAL is empty, or the length size is not 1, 2 or 4.
    static func normalizedSample(_ au: Data, nalLength: Int) -> Data? {
        guard [1, 2, 4].contains(nalLength), !au.isEmpty else { return nil }
        let bytes = [UInt8](au)
        var out = Data(capacity: bytes.count + (nalLength == 4 ? 0 : 64))
        var i = 0
        while i < bytes.count {
            guard i + nalLength <= bytes.count else { return nil }
            var n = 0
            for k in 0..<nalLength { n = n << 8 | Int(bytes[i + k]) }
            i += nalLength
            guard n > 0, i + n <= bytes.count else { return nil }
            if nalLength == 4 { out.append(contentsOf: bytes[(i - 4)..<(i + n)]) }
            else { bvPut32(&out, UInt32(n)); out.append(contentsOf: bytes[i..<(i + n)]) }
            i += n
        }
        return out
    }

    // MARK: Per-browser state

    /// Each browser's own media timeline. Screen frames come when the window changes, not on a clock,
    /// and MSE treats a jump in decode time as a gap it will not play across, so time advances by
    /// each frame's estimated duration (the last interval, 1/120 s to 1/15 s) and never jumps.
    struct Timeline: Equatable {
        static let timescale = 90_000.0
        var sequence: UInt32 = 0
        var nextDecode: UInt64 = 0
        var lastTimestamp: Double?
        var lastDuration: UInt32 = 1500

        mutating func next(timestamp: Double) -> (sequence: UInt32, decode: UInt64, duration: UInt32) {
            if let last = lastTimestamp {
                let delta = min(max(timestamp - last, 1.0 / 120), 1.0 / 15)
                lastDuration = UInt32((delta * Self.timescale).rounded())
            }
            lastTimestamp = timestamp
            sequence &+= 1
            let decode = nextDecode
            nextDecode += UInt64(lastDuration)
            return (sequence, decode, lastDuration)
        }
    }

    /// Each browser's frame admission: a browser that falls more than `dropAbove` bytes behind skips
    /// frames until a keyframe arrives with no more than `resumeBelow` still unsent. It starts waiting
    /// for its first keyframe.
    struct Pacing: Equatable {
        static let dropAbove = 4 << 20
        static let resumeBelow = 1 << 20
        var waitingForKeyframe = true

        mutating func admit(keyframe: Bool, unsent: Int) -> Bool {
            if unsent > Self.dropAbove { waitingForKeyframe = true; return false }
            if waitingForKeyframe {
                guard keyframe, unsent <= Self.resumeBelow else { return false }
                waitingForKeyframe = false
            }
            return true
        }
    }

    // MARK: Release

    /// The gates StreamServer.broadcast checked before it offered a frame, read again when the frame
    /// leaves the browser's queue: nothing the lock withholds now, and no scoped share now.
    static func stillAdmitted(withheld: Bool, scopedShare: Bool) -> Bool { !withheld && !scopedShare }

    /// The last step before a frame offered to the browser view goes to the network. On `gateQueue`
    /// (StreamServer's, where the lock and scoped-share state change), `admits` reads the gates again
    /// and `send` runs only while they still admit the frame, as credit delivery does for a device.
    /// Returns whether it was sent; a frame they no longer admit is dropped. Never call it on `gateQueue`.
    static func releaseFrame(on gateQueue: DispatchQueue, admits: () -> Bool, send: () -> Void) -> Bool {
        gateQueue.sync {
            guard admits() else { return false }
            send()
            return true
        }
    }

    // MARK: Bytes

    private static let matrix = u32s(0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000)

    static func box(_ type: String, _ payload: Data) -> Data {
        var d = Data(capacity: 8 + payload.count)
        bvPut32(&d, UInt32(8 + payload.count))
        d.append(Data(type.utf8))
        d.append(payload)
        return d
    }

    static func fullBox(_ type: String, _ version: UInt8, _ flags: UInt32, _ payload: Data) -> Data {
        var head = Data([version])
        head.append(UInt8((flags >> 16) & 0xFF)); head.append(UInt8((flags >> 8) & 0xFF)); head.append(UInt8(flags & 0xFF))
        return box(type, head + payload)
    }

    private static func u32s(_ values: UInt32...) -> Data {
        var d = Data(capacity: values.count * 4)
        for v in values { bvPut32(&d, v) }
        return d
    }

    /// The NAL payload with each emulation-prevention byte (00 00 03) removed.
    static func unescaped(_ d: Data) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(d.count)
        var zeros = 0
        for b in d {
            if zeros >= 2 && b == 3 { zeros = 0; continue }
            out.append(b)
            zeros = b == 0 ? zeros + 1 : 0
        }
        return out
    }

    struct BitReader {
        private let bytes: [UInt8]
        private var position = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func bits(_ n: Int) -> UInt64? {
            guard n <= 64, position + n <= bytes.count * 8 else { return nil }
            var v: UInt64 = 0
            for _ in 0..<n {
                let bit = (bytes[position >> 3] >> (7 - UInt8(position & 7))) & 1
                v = v << 1 | UInt64(bit)
                position += 1
            }
            return v
        }

        mutating func skip(_ n: Int) -> Bool { guard position + n <= bytes.count * 8 else { return false }; position += n; return true }

        /// Exp-Golomb ue(v), up to 31 leading zeros.
        mutating func ue() -> UInt64? {
            var zeros = 0
            while true {
                guard let b = bits(1) else { return nil }
                if b == 1 { break }
                zeros += 1
                guard zeros < 32 else { return nil }
            }
            guard let rest = bits(zeros) else { return nil }
            return (1 << UInt64(zeros)) - 1 + rest
        }
    }
}

private func bvPut16(_ d: inout Data, _ v: UInt16) { d.append(UInt8(v >> 8)); d.append(UInt8(v & 0xFF)) }
private func bvPut32(_ d: inout Data, _ v: UInt32) {
    d.append(UInt8(v >> 24)); d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)); d.append(UInt8(v & 0xFF))
}
