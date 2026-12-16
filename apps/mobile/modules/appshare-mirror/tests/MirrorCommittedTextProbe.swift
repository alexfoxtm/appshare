import Foundation

// Offline probe for the committed-text splitter in MirrorTransport.swift: the
// Mac refuses one text event over 8 KiB of UTF-8 or carrying a control, so a
// long paste must become ordered pieces it accepts, cut only between extended
// grapheme clusters, with newline, tab, backspace and delete as HID pairs in
// order. A string over the phone's own event bound sends nothing. It opens no
// view, socket or wire.

@main
private struct MirrorCommittedTextProbe {
  private static var checks = 0
  private static let scope = "11111111-1111-4111-8111-111111111111"

  static func main() {
    // Today's sizes: only the long ones exceed the Mac's text bound.
    checkSplit(String(repeating: "a", count: 100), pieces: [100])
    checkSplit(String(repeating: "a", count: 5_000), pieces: [5_000])
    checkSplit(String(repeating: "a", count: 9_000), pieces: [8_192, 808])
    checkSplit(String(repeating: "a", count: 8_192), pieces: [8_192])
    checkSplit(String(repeating: "a", count: 8_193), pieces: [8_192, 1])

    // 2,048 four-byte emoji are exactly the bound; one more starts a second run.
    checkSplit(String(repeating: "🙂", count: 2_048), pieces: [8_192])
    checkSplit(String(repeating: "🙂", count: 2_049), pieces: [8_192, 4])

    // A flag is two regional indicators in one cluster: a scalar-wise cut at
    // the bound would leave a lone indicator on each side.
    checkSplit(String(repeating: "a", count: 8_188) + "🇺🇸", pieces: [8_188, 8])

    // A base and its combining mark stay together even at the bound.
    checkSplit(String(repeating: "a", count: 8_191) + "e\u{301}", pieces: [8_191, 3])

    // Exactly the phone's own bound still goes; one byte more sends nothing.
    let whole = MirrorCommittedText.maxEventBytes
    checkSplit(String(repeating: "a", count: whole), pieces: Array(repeating: 8_192, count: 8))
    check(MirrorCommittedText.events(String(repeating: "a", count: whole + 1)).isEmpty)
    check(MirrorCommittedText.events("").isEmpty)

    // Newlines and the other text-refused keys travel as ordered HID pairs.
    check(tags(MirrorCommittedText.events("ab\ncd")) == ["t:ab", "k:40:1:0", "k:40:0:0", "t:cd"])
    check(tags(MirrorCommittedText.events("a\r\nb")) == ["t:a", "k:40:1:0", "k:40:0:0", "t:b"])
    check(
      tags(MirrorCommittedText.events("\t\u{8}\u{7f}")) == [
        "k:43:1:0", "k:43:0:0", "k:42:1:0", "k:42:0:0", "k:76:1:0", "k:76:0:0",
      ])

    // A unit the Mac refuses is dropped, not the run around it: even inside
    // one cluster (a private-use function key beside a letter) only it goes.
    check(texts(MirrorCommittedText.events("a\u{0}b\u{2028}c")) == ["abc"])
    check(texts(MirrorCommittedText.events("a\u{F700}b")) == ["ab"])

    // Interleaving keeps wire order: run, key pair, run...
    check(
      tags(MirrorCommittedText.events("aa\nbb\ncc")) == [
        "t:aa", "k:40:1:0", "k:40:0:0", "t:bb", "k:40:1:0", "k:40:0:0", "t:cc",
      ])

    print("MIRROR COMMITTED TEXT PROBE: \(checks) assertions passed")
  }

  /// Every piece is accepted by the Mac's own text rule, is bounded on the
  /// wire, and the cuts fall on grapheme boundaries of the whole string.
  private static func checkSplit(_ text: String, pieces expected: [Int]) {
    let events = MirrorCommittedText.events(text)
    check(events.allSatisfy { if case .text = $0 { return true } else { return false } },
          "printable text is only text events")
    let pieces = texts(events)
    check(pieces.joined() == text, "every byte arrives in order")
    check(pieces.map { $0.utf8.count } == expected, "piece sizes: \(pieces.map { $0.utf8.count })")
    check(pieces.allSatisfy(macAccepts), "every piece passes the Mac's text rule")
    check(events.allSatisfy { $0.payload(scopedWindowSwitch: scope) != nil },
          "every event is bounded on the wire")
    let boundaries = graphemeBoundaries(text)
    var offset = 0
    for piece in pieces {
      offset += piece.utf8.count
      check(boundaries.contains(offset), "cut inside a grapheme at \(offset)")
    }
  }

  /// The Mac's `ScopedFieldFocus.accepts(.text)`, copied so the probe holds
  /// the splitter to the host's rule rather than to itself.
  private static func macAccepts(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= 8_192 && text.utf16.allSatisfy {
      $0 >= 0x20 && !(0x7f...0x9f).contains($0) && !(0x2028...0x2029).contains($0)
        && !(0xf700...0xf8ff).contains($0)
    }
  }

  private static func texts(_ events: [MirrorInput]) -> [String] {
    events.compactMap { event in
      guard case let .text(text) = event else { return nil }
      return text
    }
  }

  private static func tags(_ events: [MirrorInput]) -> [String] {
    events.map { event in
      switch event {
      case let .text(text): return "t:\(text)"
      case let .key(usage, down, modifiers): return "k:\(usage):\(down ? 1 : 0):\(modifiers)"
      case .pointer, .scroll: return "other"
      }
    }
  }

  private static func graphemeBoundaries(_ text: String) -> Set<Int> {
    var offsets: Set<Int> = [0]
    var offset = 0
    for character in text {
      offset += String(character).utf8.count
      offsets.insert(offset)
    }
    return offsets
  }

  private static func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
    checks += 1
  }
}
