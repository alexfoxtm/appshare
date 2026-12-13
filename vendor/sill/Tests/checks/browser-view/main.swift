// swiftc -O Sources/SillHost/BrowserViewWire.swift Sources/StreamProtocol/StreamMessage.swift \
//     Tests/checks/browser-view/main.swift -o .build/checks/browser-view/check
import Foundation

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    if condition() { passed += 1; print("ok \(name)") } else { failed += 1; print("FAIL: \(name)") }
}

typealias W = BrowserViewWire

// Parameter sets and hvcC from VideoToolbox's HEVC encoder (kVTCompressionPropertyKey_RealTime, BGRA
// input), 2026-12-09: 1366×768 (cropped from 1376×768) and the 1920×1080 SPS (cropped from 1088).
let vps: [UInt8] = [0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xB0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x78, 0x15, 0xC0, 0x90]
let sps1366: [UInt8] = [0x42, 0x01, 0x01, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xB0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x78, 0xA0, 0x02, 0xB0, 0x80, 0x30, 0x1C, 0xDE, 0x20, 0x57, 0xB9, 0x16, 0x54, 0x40]
let pps: [UInt8] = [0x44, 0x01, 0xC0, 0x2C, 0xBD, 0x14, 0xD9]
let vtHvcC: [UInt8] = [0x01, 0x01, 0x60, 0x00, 0x00, 0x00, 0xB0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x78, 0xF0, 0x00, 0xFC, 0xFD, 0xF8, 0xF8, 0x00, 0x00, 0x0B, 0x03, 0xA0, 0x00, 0x01, 0x00, 0x18, 0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xB0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x78, 0x15, 0xC0, 0x90, 0xA1, 0x00, 0x01, 0x00, 0x1F, 0x42, 0x01, 0x01, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xB0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x78, 0xA0, 0x02, 0xB0, 0x80, 0x30, 0x1C, 0xDE, 0x20, 0x57, 0xB9, 0x16, 0x54, 0x40, 0xA2, 0x00, 0x01, 0x00, 0x07, 0x44, 0x01, 0xC0, 0x2C, 0xBD, 0x14, 0xD9]
let sps1080: [UInt8] = [0x42, 0x01, 0x01, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xB0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x78, 0xA0, 0x03, 0xC0, 0x80, 0x11, 0x07, 0xCB, 0x88, 0x15, 0xEE, 0x45, 0x95, 0x10]

// MARK: Setting
check(W.port(fromSetting: nil) == nil && W.port(fromSetting: "") == nil && W.port(fromSetting: "0") == nil
      && W.port(fromSetting: "off") == nil, "unset, empty, 0 and off keep the browser view off")
check(W.port(fromSetting: "1") == W.defaultPort && W.port(fromSetting: " ON ") == W.defaultPort, "on listens on the default port")
check(W.port(fromSetting: "9000") == 9000, "a port listens there")
check(W.port(fromSetting: "80") == nil && W.port(fromSetting: "70000") == nil && W.port(fromSetting: "maybe") == nil,
      "a privileged, out-of-range or unknown value is off")

// MARK: Routes
let token = W.makeToken()
func head(_ line: String) -> Data { Data((line + "\r\nHost: mac.local\r\n\r\n").utf8) }
check(token.count == 64 && token.allSatisfy({ "0123456789abcdef".contains($0) }) && token != W.makeToken(),
      "the token is 64 fresh hex digits")
check(W.route(head: head("GET /\(token)/ HTTP/1.1"), token: token) == .page, "the page with a slash")
check(W.route(head: head("GET /\(token) HTTP/1.1"), token: token) == .page, "the page without a slash")
check(W.route(head: head("GET /\(token)/?x=1 HTTP/1.1"), token: token) == .page, "a query string is ignored")
check(W.route(head: head("GET /\(token)/stream HTTP/1.1"), token: token) == .stream, "the stream")
check(W.route(head: head("GET / HTTP/1.1"), token: token) == .notFound, "the root is not served")
check(W.route(head: head("GET /\(token.dropLast())/stream HTTP/1.1"), token: token) == .notFound, "a short token is refused")
var wrong = Array(token); wrong[63] = wrong[63] == "a" ? "b" : "a"
check(W.route(head: head("GET /\(String(wrong))/ HTTP/1.1"), token: token) == .notFound, "a token wrong in its last digit is refused")
check(W.route(head: head("GET /\(token)/stream/x HTTP/1.1"), token: token) == .notFound, "a deeper path is refused")
check(W.route(head: head("GET /\(token)/input HTTP/1.1"), token: token) == .notFound, "no other path under the token")
check(W.route(head: head("POST /\(token)/stream HTTP/1.1"), token: token) == .badMethod, "only GET")
check(W.route(head: head("GET /\(token)/"), token: token) == .badRequest, "a request line without a version")
check(W.route(head: Data("garbage".utf8), token: token) == .badRequest, "no request line")
check(!W.tokenMatches("", "") && !W.tokenMatches("ab", "abc") && W.tokenMatches("abc", "abc"), "token match needs equal non-empty")
let page = String(data: W.responseHead(status: "200 OK", contentType: "text/html", contentLength: 5), encoding: .utf8) ?? ""
check(page.hasPrefix("HTTP/1.1 200 OK\r\n") && page.contains("Cache-Control: no-store\r\n")
      && page.contains("Referrer-Policy: no-referrer\r\n") && page.contains("Content-Length: 5\r\n")
      && page.contains("Connection: close\r\n") && page.hasSuffix("\r\n\r\n"), "response head")

// MARK: Peers
check(W.isLocalPeer([127, 0, 0, 1]) && W.isLocalPeer([10, 1, 2, 3]) && W.isLocalPeer([172, 16, 0, 1])
      && W.isLocalPeer([172, 31, 255, 1]) && W.isLocalPeer([192, 168, 1, 20]) && W.isLocalPeer([169, 254, 3, 4]),
      "loopback, RFC 1918 and link-local IPv4 are local")
check(!W.isLocalPeer([172, 32, 0, 1]) && !W.isLocalPeer([100, 64, 0, 1]) && !W.isLocalPeer([8, 8, 8, 8])
      && !W.isLocalPeer([192, 169, 1, 1]), "172.32, Tailscale's 100.64 and public IPv4 are not")
var v6 = [UInt8](repeating: 0, count: 16)
v6[15] = 1; check(W.isLocalPeer(v6), "::1 is local")
v6 = [UInt8](repeating: 0, count: 16); v6[0] = 0xFE; v6[1] = 0x80; check(W.isLocalPeer(v6), "fe80:: is local")
v6[0] = 0xFD; v6[1] = 0x12; check(W.isLocalPeer(v6), "fd12:: is local")
v6[0] = 0x20; v6[1] = 0x01; check(!W.isLocalPeer(v6), "2001:: is not")
v6 = [UInt8](repeating: 0, count: 16); v6[10] = 0xFF; v6[11] = 0xFF; v6[12] = 192; v6[13] = 168; v6[14] = 1; v6[15] = 9
check(W.isLocalPeer(v6), "::ffff:192.168.1.9 is local")
v6[12] = 8; v6[13] = 8; check(!W.isLocalPeer(v6), "::ffff:8.8.1.9 is not")
check(!W.isLocalPeer([]) && !W.isLocalPeer([1, 2, 3]), "other lengths are not")

// MARK: SPS, codec, hvcC
check(W.unescaped(Data([0x00, 0x00, 0x03, 0x01, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03])) == [0, 0, 1, 0, 0, 0, 0],
      "emulation prevention bytes go")
if let s = W.parseSPS(Data(sps1366)) {
    check(s.width == 1366 && s.height == 768, "1366×768 after its conformance window")
    check(s.profileIdc == 1 && s.tier == 0 && s.levelIdc == 120 && s.chromaFormatIdc == 1
          && s.bitDepthLuma == 8 && s.bitDepthChroma == 8 && s.maxSubLayersMinus1 == 0, "Main, level 4, 4:2:0, 8 bit")
    check(W.codecString(s) == "hvc1.1.6.L120.B0", "codec string")
    check([UInt8](W.hvcC(s, sets: [Data(vps), Data(sps1366), Data(pps)])) == vtHvcC, "hvcC matches VideoToolbox's byte for byte")
} else { check(false, "1366×768 SPS parses") }
if let s = W.parseSPS(Data(sps1080)) { check(s.width == 1920 && s.height == 1080, "1920×1080 after its conformance window") }
else { check(false, "1920×1080 SPS parses") }
check(W.parseSPS(Data(vps)) == nil, "a VPS is not an SPS")
check(W.parseSPS(Data(sps1366.prefix(18))) == nil, "a truncated SPS is refused")
var space = W.parseSPS(Data(sps1366))!
space.profileSpace = 2; space.tier = 1; space.constraints = [0, 0, 0, 0, 0, 0]
check(W.codecString(space) == "hvc1.B1.6.H120", "profile space letter, high tier, no constraint bytes")

// MARK: Boxes
struct Box { let type: String; let body: Data }
func boxes(_ d: Data) -> [Box]? {
    var out: [Box] = [], i = d.startIndex
    while i < d.endIndex {
        guard d.endIndex - i >= 8 else { return nil }
        let size = Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
        guard size >= 8, i + size <= d.endIndex else { return nil }
        out.append(Box(type: String(decoding: d[(i + 4)..<(i + 8)], as: UTF8.self), body: Data(d[(i + 8)..<(i + size)])))
        i += size
    }
    return out
}
func child(_ d: Data, _ path: [String], skip: [String: Int] = [:]) -> Data? {
    var current = d
    for name in path {
        guard let found = boxes(current)?.first(where: { $0.type == name }) else { return nil }
        current = found.body.dropFirst(skip[name] ?? 0)
    }
    return current
}
func u32(_ d: Data, _ at: Int) -> UInt32 {
    let s = d.startIndex + at
    return UInt32(d[s]) << 24 | UInt32(d[s + 1]) << 16 | UInt32(d[s + 2]) << 8 | UInt32(d[s + 3])
}

let ps = ParameterSets(nalUnitHeaderLength: 4, sets: [Data(vps), Data(sps1366), Data(pps)])
if let made = W.initSegment(ps) {
    check(made.codec == "hvc1.1.6.L120.B0", "init segment's codec")
    check(boxes(made.segment)?.map(\.type) == ["ftyp", "moov"], "init segment is ftyp then moov")
    check(child(made.segment, ["moov"]).flatMap(boxes)?.map(\.type) == ["mvhd", "trak", "mvex"], "moov holds mvhd, trak, mvex")
    let hvcC = child(made.segment, ["moov", "trak", "mdia", "minf", "stbl", "stsd", "hvc1", "hvcC"],
                     skip: ["stsd": 8, "hvc1": 78])
    check(hvcC.map { [UInt8]($0) } == vtHvcC, "the sample entry carries VideoToolbox's hvcC")
    let entry = child(made.segment, ["moov", "trak", "mdia", "minf", "stbl", "stsd", "hvc1"], skip: ["stsd": 8])
    check(entry.map { Int($0[$0.startIndex + 24]) << 8 | Int($0[$0.startIndex + 25]) } == 1366
          && entry.map { Int($0[$0.startIndex + 26]) << 8 | Int($0[$0.startIndex + 27]) } == 768, "sample entry size")
    if let tkhd = child(made.segment, ["moov", "trak", "tkhd"]) {
        check(u32(tkhd, 12) == 1 && u32(tkhd, 76) == 1366 << 16 && u32(tkhd, 80) == 768 << 16, "tkhd track 1 and size")
    } else { check(false, "tkhd present") }
    if let mdhd = child(made.segment, ["moov", "trak", "mdia", "mdhd"]) { check(u32(mdhd, 12) == 90_000, "90 kHz media timescale") }
    else { check(false, "mdhd present") }
    if let trex = child(made.segment, ["moov", "mvex", "trex"]) { check(u32(trex, 4) == 1 && u32(trex, 8) == 1, "trex for track 1") }
    else { check(false, "trex present") }
} else { check(false, "init segment builds") }
check(W.initSegment(ParameterSets(nalUnitHeaderLength: 4, sets: [Data(vps), Data(pps)])) == nil, "no SPS, no init segment")

let sample = Data([0, 0, 0, 3, 0x26, 0x01, 0xAF, 0, 0, 0, 2, 0x02, 0x01])
let media = W.mediaSegment(sequence: 7, decodeTime: 0x1_0000_0005, duration: 1500, keyframe: true, sample: sample)
if let top = boxes(media), top.map(\.type) == ["moof", "mdat"], let moof = child(media, ["moof"]) {
    check(top[1].body == sample, "mdat holds the sample")
    let moofSize = top[0].body.count + 8
    if let mfhd = child(moof, ["mfhd"]), let tfdt = child(moof, ["traf", "tfdt"]), let trun = child(moof, ["traf", "trun"]),
       let tfhd = child(moof, ["traf", "tfhd"]) {
        check(u32(mfhd, 4) == 7, "sequence number")
        check(tfhd[tfhd.startIndex + 1] == 0x02 && u32(tfhd, 4) == 1, "tfhd: default base is moof, track 1")
        check(tfdt.first == 1 && u32(tfdt, 4) == 1 && u32(tfdt, 8) == 5, "64-bit decode time")
        check(u32(trun, 0) & 0xFFFFFF == 0x000701 && u32(trun, 4) == 1, "trun flags and one sample")
        check(Int(u32(trun, 8)) == moofSize + 8, "data offset points past the mdat header")
        check(media.subdata(in: Int(u32(trun, 8))..<media.count) == sample, "data offset lands on the sample")
        check(u32(trun, 12) == 1500 && u32(trun, 16) == UInt32(sample.count) && u32(trun, 20) == 0x0200_0000, "keyframe sample fields")
    } else { check(false, "moof children present") }
} else { check(false, "media segment is moof then mdat") }
let delta = W.mediaSegment(sequence: 8, decodeTime: 1500, duration: 1500, keyframe: false, sample: sample)
if let trun = child(delta, ["moof", "traf", "trun"]) { check(u32(trun, 20) == 0x0101_0000, "delta sample is non-sync and dependent") }
else { check(false, "delta trun present") }

// MARK: Samples
check(W.normalizedSample(sample, nalLength: 4) == sample, "4-byte lengths pass unchanged")
check(W.normalizedSample(Data([0, 3, 0x26, 0x01, 0xAF, 0, 2, 0x02, 0x01]), nalLength: 2) == sample, "2-byte lengths become 4")
check(W.normalizedSample(Data([3, 0x26, 0x01, 0xAF]), nalLength: 1) == Data([0, 0, 0, 3, 0x26, 0x01, 0xAF]), "1-byte lengths become 4")
check(W.normalizedSample(Data([0, 0, 0, 9, 1, 2]), nalLength: 4) == nil, "a length past the end is refused")
check(W.normalizedSample(Data([0, 0, 0, 0, 0, 0, 0, 1, 5]), nalLength: 4) == nil, "an empty NAL is refused")
check(W.normalizedSample(Data([0, 0, 1]), nalLength: 4) == nil, "a cut length is refused")
check(W.normalizedSample(sample, nalLength: 3) == nil && W.normalizedSample(Data(), nalLength: 4) == nil,
      "length size 3 and an empty unit are refused")

// MARK: Timeline and pacing
var t = W.Timeline()
let a = t.next(timestamp: 100), b = t.next(timestamp: 100 + 1.0 / 30), c = t.next(timestamp: 105), d = t.next(timestamp: 105.0001)
check(a.sequence == 1 && a.decode == 0 && a.duration == 1500, "first frame: time 0, 1/60 s")
check(b.decode == 1500 && b.duration == 3000, "next frame follows on, lasting the last interval")
check(c.decode == 4500 && c.duration == 6000, "a five-second pause lasts at most 1/15 s: no gap")
check(d.decode == 10_500 && d.duration == 750, "a burst lasts at least 1/120 s")

var p = W.Pacing()
check(!p.admit(keyframe: false, unsent: 0), "a new browser waits for a keyframe")
check(p.admit(keyframe: true, unsent: 0) && p.admit(keyframe: false, unsent: 100), "a keyframe starts it")
check(!p.admit(keyframe: false, unsent: W.Pacing.dropAbove + 1) && p.waitingForKeyframe, "falling 4 MB behind drops it")
check(!p.admit(keyframe: false, unsent: 0), "deltas stay dropped until a keyframe")
check(!p.admit(keyframe: true, unsent: W.Pacing.resumeBelow + 1), "a keyframe with over 1 MB unsent waits")
check(p.admit(keyframe: true, unsent: W.Pacing.resumeBelow), "a keyframe once drained resumes")

// MARK: Release
// The repro: a window frame passes broadcast's gates on the stream queue and waits on the browser
// queue while the Mac registers the lock there. When the browser's work runs, the frame is dropped.
final class Gates { var locked = false; var scoped = false; var sent: [String] = [] }
func queuedFrame(_ name: String, while change: ((Gates) -> Void)?) -> [String] {
    let streamQueue = DispatchQueue(label: "check.stream"), browserQueue = DispatchQueue(label: "check.browser")
    let gates = Gates(), done = DispatchSemaphore(value: 0)
    browserQueue.suspend()   // the frame waits here
    streamQueue.sync {       // broadcast: past the lock and scoped-share gates, then offered
        guard W.stillAdmitted(withheld: gates.locked, scopedShare: gates.scoped) else { return }
        browserQueue.async {
            _ = W.releaseFrame(on: streamQueue,
                               admits: { W.stillAdmitted(withheld: gates.locked, scopedShare: gates.scoped) },
                               send: { gates.sent.append(name) })
            done.signal()
        }
    }
    if let change { streamQueue.sync { change(gates) } }   // the lock or a scoped share registers
    browserQueue.resume()
    done.wait()
    return streamQueue.sync { gates.sent }
}
check(queuedFrame("window", while: nil) == ["window"], "a queued frame goes out while the gates still admit it")
check(queuedFrame("window", while: { $0.locked = true }).isEmpty, "a frame queued before the lock is not sent after it")
check(queuedFrame("window", while: { $0.scoped = true }).isEmpty, "a frame queued before a scoped share is not sent after it")
check(!W.stillAdmitted(withheld: true, scopedShare: false) && !W.stillAdmitted(withheld: false, scopedShare: true)
      && W.stillAdmitted(withheld: false, scopedShare: false), "both gates must still admit")

// MARK: Records
let r = W.record(W.recordMedia, Data([9, 8, 7]))
check(r == Data([2, 0, 0, 0, 3, 9, 8, 7]), "record: type, 4-byte length, payload")
let ir = W.initRecord(codec: "hvc1.1.6.L120.B0", segment: Data([1, 2]))
check(ir.first == 1 && u32(ir, 1) == UInt32(ir.count - 5) && ir[5] == 16
      && String(decoding: ir[6..<22], as: UTF8.self) == "hvc1.1.6.L120.B0" && ir.suffix(2) == Data([1, 2]),
      "init record: codec length, codec, segment")
check(W.statusRecord("hi") == Data([3, 0, 0, 0, 2, 0x68, 0x69]), "status record")

print("browser-view: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
