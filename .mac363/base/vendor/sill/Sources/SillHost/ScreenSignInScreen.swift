import Foundation
import StreamProtocol

/// AppShare's interactive screen sign-in (ScreenSignIn, `Hello.screenSignInDisplay` 1, an `open` with body [1]): after
/// Apple's Screen Sharing accepted the account and its normal shared session attached (ScreenSignInRFB), the host reads
/// the lock screen through that one authenticated RFB socket and passes the device's own pointer and keys back into it.
/// Nothing here reads, keeps or types a credential, and nothing posts an event on this Mac: Screen Sharing itself turns
/// the forwarded RFB input into input at its own login window.
///
/// What the host sends Screen Sharing, standard RFB 3.8 only (`setup`, `request`, `input`):
/// - SetPixelFormat: 32 bits per pixel, depth 24, little-endian, true colour, 255 per channel at shifts 16/8/0, so a
///   pixel is B, G, R, X in memory.
/// - SetEncodings: Raw (0) alone; no pseudo-encodings, no cursor, no clipboard extension.
/// - FramebufferUpdateRequest: the selected region first, incremental afterwards, at most one outstanding.
/// - PointerEvent and KeyEvent built from the device's validated `interaction` body, never anything else.
///
/// What it takes from Screen Sharing (`feed`): FramebufferUpdate with Raw rectangles inside the server framebuffer.
/// Only pixels within the selected region are copied into a bounded framebuffer (`maxPixels`). SetColourMapEntries,
/// Bell and bounded ServerCutText are skipped. Other message types, encodings and out-of-bounds rectangles end the
/// attempt (`feed` returns false). Checked with synthetic RFB bytes (Tests/checks/screen-sign-in).
final class ScreenSignInScreen {
    /// The largest side Screen Sharing may report (a framebuffer past it ends the attempt).
    static let maxDimension = 16_384
    /// The most pixels the host assembles (an 8K display fits); 4 bytes each.
    static let maxPixels = 36_000_000
    /// The most rectangles one FramebufferUpdate may carry.
    static let maxRects = 16_384
    /// The longest ServerCutText the host skips (it is never kept); past it, the attempt ends.
    static let maxSkippedText = 1 << 20

    struct Region: Equatable, Sendable {
        let x: Int
        let y: Int
        let width: Int
        let height: Int
    }

    private let serverWidth: Int
    private let serverHeight: Int
    private let region: Region
    var width: Int { region.width }
    var height: Int { region.height }
    var bytesPerRow: Int { width * 4 }
    /// The framebuffer, B G R X per pixel, `height` rows of `bytesPerRow`. Nil once discarded.
    private(set) var pixels: UnsafeMutableRawPointer?
    /// Pixels changed since the last `taken()`.
    private(set) var dirty = false
    /// FramebufferUpdate messages completed so far.
    private(set) var updates = 0

    private enum Phase {
        case messageType
        case updateHeader                       // padding, rectangle count
        case rectHeader(left: Int)              // 12 bytes per rectangle
        case raw(x: Int, y: Int, w: Int, h: Int, row: Int, col: Int, left: Int)   // col in bytes
        case colourMapHeader                    // padding, first colour, count
        case cutTextHeader                      // three padding bytes, length
        case skip(Int, then: Skipped)
        case failed
    }
    private enum Skipped { case message, rects(Int) }
    private var phase = Phase.messageType
    private var header = [UInt8]()

    /// A region of Screen Sharing's ServerInit framebuffer, or the full framebuffer when no region is supplied.
    init?(width: Int, height: Int, region: Region? = nil) {
        guard (1...Self.maxDimension).contains(width), (1...Self.maxDimension).contains(height) else { return nil }
        let selected = region ?? Region(x: 0, y: 0, width: width, height: height)
        guard (1...width).contains(selected.width), (1...height).contains(selected.height),
              (0...(width - selected.width)).contains(selected.x),
              (0...(height - selected.height)).contains(selected.y),
              selected.width * selected.height <= Self.maxPixels else { return nil }
        self.serverWidth = width
        self.serverHeight = height
        self.region = selected
        let size = selected.width * selected.height * 4
        guard let p = calloc(size, 1) else { return nil }
        pixels = p
    }

    deinit { free(pixels) }

    /// Drops the framebuffer at once (cancel, revoke, end): nothing of it can be shown afterwards.
    func discard() {
        if let p = pixels { memset(p, 0, width * height * 4); free(p) }
        pixels = nil
        dirty = false
        phase = .failed
        header = []
    }

    var failed: Bool { if case .failed = phase { return true }; return false }
    /// No server message is half read. The relay takes a picture only between messages.
    var betweenMessages: Bool { if case .messageType = phase { return true }; return false }

    /// Marks the current pixels as taken for a picture.
    func taken() { dirty = false }

    // MARK: What the host sends

    /// SetPixelFormat (fixed 32-bit B G R X), SetEncodings (Raw alone) and the first update request.
    func setup() -> Data {
        var d = Data([0, 0, 0, 0, 32, 24, 0, 1])
        d.append(contentsOf: [0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
        d.append(contentsOf: [2, 0, 0, 1, 0, 0, 0, 0])
        d.append(request(incremental: false))
        return d
    }

    /// A FramebufferUpdateRequest in server framebuffer coordinates.
    func request(incremental: Bool) -> Data {
        var d = Data([3, incremental ? 1 : 0])
        for value in [region.x, region.y, width, height] {
            d.append(UInt8(value >> 8))
            d.append(UInt8(value & 0xff))
        }
        return d
    }

    /// One validated device interaction, as the RFB message for Screen Sharing: a PointerEvent with the device's
    /// normalized position mapped onto the selected region, or a KeyEvent as it came.
    func input(_ i: Interaction) -> Data {
        switch i {
        case .pointer(let mask, let nx, let ny):
            let x = region.x + Self.map(nx, width), y = region.y + Self.map(ny, height)
            return Data([5, mask, UInt8(x >> 8), UInt8(x & 0xff), UInt8(y >> 8), UInt8(y & 0xff)])
        case .key(let down, let keysym):
            return Data([4, down ? 1 : 0, 0, 0,
                         UInt8(keysym >> 24), UInt8((keysym >> 16) & 0xff), UInt8((keysym >> 8) & 0xff), UInt8(keysym & 0xff)])
        }
    }

    /// Maps 0…65535 across the picture onto 0…size-1 across the region.
    static func map(_ n: UInt16, _ size: Int) -> Int {
        min(size - 1, (Int(n) * (size - 1) + 32_767) / 65_535)
    }

    // MARK: The device's interaction

    /// The device's `interaction` body, checked again here with the wire's own rule (`ScreenSignIn.validInteraction`:
    /// a standard PointerEvent, type 5, mask 0 or 1, normalized x and y as unsigned 16-bit big-endian; or a KeyEvent,
    /// type 4, down 0 or 1, two zero bytes, one of the wire's bounded keysyms, 32-bit big-endian), then read field by
    /// field from what it accepted.
    enum Interaction: Equatable {
        case pointer(mask: UInt8, x: UInt16, y: UInt16)
        case key(down: Bool, keysym: UInt32)

        init?(_ body: Data) {
            guard ScreenSignIn.validInteraction(body) else { return nil }
            let b = [UInt8](body)
            if b[0] == 5 {
                self = .pointer(mask: b[1], x: UInt16(b[2]) << 8 | UInt16(b[3]), y: UInt16(b[4]) << 8 | UInt16(b[5]))
            } else {
                self = .key(down: b[1] == 1, keysym: UInt32(b[4]) << 24 | UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7]))
            }
        }
    }

    // MARK: What Screen Sharing sends

    /// Takes Screen Sharing's bytes after its ServerInit. False: a violation; the attempt ends and nothing more is read.
    @discardableResult
    func feed(_ data: Data) -> Bool {
        guard !failed, pixels != nil else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i < bytes.count {
                guard step(bytes, &i) else { fail(); return false }
            }
            return true
        }
    }

    private func fail() {
        phase = .failed
        header = []
    }

    /// Fills `header` up to `n` bytes; true once it holds them.
    private func collect(_ n: Int, _ bytes: UnsafeBufferPointer<UInt8>, _ i: inout Int) -> Bool {
        let take = min(n - header.count, bytes.count - i)
        if take > 0 { header.append(contentsOf: bytes[i..<(i + take)]); i += take }
        return header.count == n
    }

    private func u16(_ at: Int) -> Int { Int(header[at]) << 8 | Int(header[at + 1]) }
    private func u32(_ at: Int) -> Int { Int(header[at]) << 24 | Int(header[at + 1]) << 16 | Int(header[at + 2]) << 8 | Int(header[at + 3]) }

    private func step(_ bytes: UnsafeBufferPointer<UInt8>, _ i: inout Int) -> Bool {
        switch phase {
        case .failed:
            return false
        case .messageType:
            let t = bytes[i]; i += 1
            switch t {
            case 0: phase = .updateHeader
            case 1: phase = .colourMapHeader
            case 2: break                                   // Bell
            case 3: phase = .cutTextHeader
            default: return false
            }
            return true
        case .updateHeader:
            guard collect(3, bytes, &i) else { return true }
            let n = u16(1); header = []
            guard n <= Self.maxRects else { return false }
            if n == 0 { completeUpdate() } else { phase = .rectHeader(left: n) }
            return true
        case .rectHeader(let left):
            guard collect(12, bytes, &i) else { return true }
            let x = u16(0), y = u16(2), w = u16(4), h = u16(6), enc = u32(8)
            header = []
            guard enc == 0, x + w <= serverWidth, y + h <= serverHeight else { return false }
            if w == 0 || h == 0 {
                nextRect(left - 1)
            } else if x + w <= region.x || x >= region.x + width || y + h <= region.y || y >= region.y + height {
                phase = .skip(w * h * 4, then: .rects(left - 1))
            } else {
                phase = .raw(x: x, y: y, w: w, h: h, row: 0, col: 0, left: left - 1)
            }
            return true
        case .raw(let x, let y, let w, let h, var row, var col, let left):
            guard let base = pixels else { return false }
            let rowBytes = w * 4
            let firstVisibleByte = max(0, region.x - x) * 4
            let endVisibleByte = min(w, region.x + width - x) * 4
            while i < bytes.count, row < h {
                let n = min(rowBytes - col, bytes.count - i)
                let dstRow = y + row - region.y
                // A network fragment may start or end within a pixel.
                let first = max(col, firstVisibleByte)
                let end = min(col + n, endVisibleByte)
                if dstRow >= 0, dstRow < height, first < end {
                    let dstOffset = dstRow * bytesPerRow + (x - region.x) * 4 + first
                    (base + dstOffset).copyMemory(from: bytes.baseAddress! + (i + first - col), byteCount: end - first)
                    dirty = true
                }
                i += n; col += n
                if col == rowBytes { col = 0; row += 1 }
            }
            if row == h { nextRect(left) } else { phase = .raw(x: x, y: y, w: w, h: h, row: row, col: col, left: left) }
            return true
        case .colourMapHeader:
            guard collect(5, bytes, &i) else { return true }
            let n = u16(3); header = []
            phase = n == 0 ? .messageType : .skip(6 * n, then: .message)
            return true
        case .cutTextHeader:
            guard collect(7, bytes, &i) else { return true }
            let n = u32(3); header = []
            guard n <= Self.maxSkippedText else { return false }
            phase = n == 0 ? .messageType : .skip(n, then: .message)   // never kept, never passed
            return true
        case .skip(let n, let then):
            let take = min(n, bytes.count - i)
            i += take
            if take < n { phase = .skip(n - take, then: then); return true }
            switch then {
            case .message: phase = .messageType
            case .rects(let left): nextRect(left)
            }
            return true
        }
    }

    private func nextRect(_ left: Int) {
        if left > 0 { phase = .rectHeader(left: left) } else { completeUpdate() }
    }

    private func completeUpdate() {
        updates &+= 1
        phase = .messageType
    }
}
