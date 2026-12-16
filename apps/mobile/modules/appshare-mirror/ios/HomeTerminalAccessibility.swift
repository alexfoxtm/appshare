import Foundation

/// What the Home Terminal's VoiceOver element says, and when it may speak.
///
/// Pure so the probe proves the policy without a view, a clock or a running
/// VoiceOver: `HomeTerminalView` owns the element, the timer and the posting.
enum HomeTerminalAccessibility {
  /// The value keeps the newest lines: they are what a terminal shows.
  static let valueLineLimit = 40
  static let valueCharacterLimit = 2_000
  static let announcementLineLimit = 3
  static let announcementCharacterLimit = 400

  /// The element's value: the visible lines, trailing blank rows dropped and
  /// the newest kept when the screen is longer than a reader wants.
  static func value(from viewportText: String) -> String {
    var lines = viewportText.split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
    while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
      lines.removeLast()
    }
    if lines.count > valueLineLimit { lines.removeFirst(lines.count - valueLineLimit) }
    var text = lines.joined(separator: "\n")
    if text.count > valueCharacterLimit { text = String(text.suffix(valueCharacterLimit)) }
    return text
  }

  /// What a screen change is worth announcing: only the lines that are new
  /// since `previous`, newest kept, or the changed last line for an in-place
  /// update. Nil when nothing meaningful changed.
  static func announcement(previous: String, current: String) -> String? {
    guard current != previous else { return nil }
    let old = previous.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let new = current.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var common = 0
    while common < old.count, common < new.count, old[common] == new[common] { common += 1 }
    // A line already on the previous screen is not new output: a one-line
    // scroll or a redraw would otherwise re-read visible lines every window.
    let known = Set(old)
    var fresh = new[common...].filter {
      !$0.trimmingCharacters(in: .whitespaces).isEmpty && !known.contains($0)
    }
    if fresh.isEmpty {
      guard let last = new.last, last != old.last,
        !last.trimmingCharacters(in: .whitespaces).isEmpty
      else { return nil }
      fresh = [last]
    }
    if fresh.count > announcementLineLimit {
      fresh = Array(fresh.suffix(announcementLineLimit))
    }
    var text = fresh.joined(separator: "\n")
    if text.count > announcementCharacterLimit {
      text = String(text.suffix(announcementCharacterLimit))
    }
    return text.isEmpty ? nil : text
  }
}

/// Rate-limits Home Terminal announcements so a streaming shell cannot flood
/// VoiceOver. The view offers the latest screen and posts what comes back.
struct HomeTerminalAnnouncementGate {
  /// One announcement per interval; a burst is coalesced to its newest screen.
  static let minimumInterval: TimeInterval = 2

  private(set) var announced = ""
  private var lastPost: TimeInterval = -Double.infinity

  init() {}

  /// Takes `text` as already read, e.g. when the privacy cover hides the grid.
  mutating func rebase(to text: String) {
    announced = text
  }

  /// Offers the latest screen at `now`: the announcement to post, or the delay
  /// after which this screen should be offered again.
  mutating func offer(
    _ text: String, at now: TimeInterval
  ) -> (announcement: String?, retryAfter: TimeInterval?) {
    guard text != announced else { return (nil, nil) }
    let wait = Self.minimumInterval - (now - lastPost)
    guard wait <= 0 else { return (nil, wait) }
    lastPost = now
    let announcement = HomeTerminalAccessibility.announcement(previous: announced, current: text)
    announced = text
    return (announcement, nil)
  }
}
