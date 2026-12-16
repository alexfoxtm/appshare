import Foundation

// Offline probe for the mixed-hardware-key partition in
// MirrorKeyboardPresses.swift: one recognized special key must never swallow
// the rest of its press set. A mixed set (one special + one ordinary) sends
// the special exactly once through `keyHandler` while the ordinary press is
// still forwarded to UIKit, for began, ended and cancelled alike. A second
// recognized down for a held special key is not a second edge: it sends
// nothing and keeps the first down's modifiers until the single release. No
// view, responder or session:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorKeyboardPresses.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorKeyboardPressesProbe.swift \
//     -o /tmp/MirrorKeyboardPressesProbe && /tmp/MirrorKeyboardPressesProbe

private func special(_ usage: UInt32, modifiers: UInt32 = 0) -> MirrorHardwarePress {
  MirrorHardwarePress(usage: usage, modifiers: modifiers)
}

private func ordinary() -> MirrorHardwarePress {
  MirrorHardwarePress(usage: nil, modifiers: 0)
}

private final class Probe {
  private(set) var checks = 0

  func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
    checks += 1
  }

  func run() {
    mixedBeganForwardsOrdinaryAndSendsSpecialOnce()
    beganOrderDoesNotMatter()
    mixedEndedForwardsOrdinaryAndSendsSpecialOnce()
    mixedCancelledForwardsOrdinaryAndSendsSpecialOnce()
    strayUpIsSwallowedNeverForwarded()
    allOrdinarySetReachesUIKit()
    allSpecialSetSendsEachOnce()
    upCarriesDownModifiers()
    releaseBalancesHeld()
    forwardDeletePartitionsAsSpecial()
    backspaceAndForwardDeleteAreDistinctEdges()
    duplicateDownIsNotASecondEdge()
    duplicateDownsInOneSetKeepFirstModifiers()
    releaseAfterDuplicateCarriesOriginalModifiers()
    markedBeganLeavesEveryPressToUIKit()
    markedUpStaysWithUIKit()
    markedRepeatStaysWithUIKit()
    markedEndsBeforeReleaseStillForwardsTheUp()
    macHeldKeyStillReleasesWhileMarked()
    releaseDoesNotBalanceForwardedKeys()
    print("MIRROR KEYBOARD PRESSES PROBE: \(checks) assertions passed")
  }

  /// The reported bug: one special key set `handled` for the whole set, so a
  /// simultaneous ordinary key never reached UIKit.
  private func mixedBeganForwardsOrdinaryAndSendsSpecialOnce() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([special(MirrorHID.escape), ordinary()])
    check(downs == [.init(usage: MirrorHID.escape, modifiers: 0)], "the special is sent once")
    check(forward == [1], "the ordinary press still reaches super: \(forward)")
  }

  private func beganOrderDoesNotMatter() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([ordinary(), special(MirrorHID.tab)])
    check(downs == [.init(usage: MirrorHID.tab, modifiers: 0)])
    check(forward == [0], "the ordinary press still reaches super: \(forward)")
  }

  private func mixedEndedForwardsOrdinaryAndSendsSpecialOnce() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.escape)])
    let (ups, forward) = partition.ended([special(MirrorHID.escape), ordinary()])
    check(ups == [.init(usage: MirrorHID.escape, modifiers: 0)], "the special up is sent once")
    check(forward == [1], "the ordinary release still reaches super: \(forward)")
  }

  private func mixedCancelledForwardsOrdinaryAndSendsSpecialOnce() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.leftArrow)])
    let (ups, forward) = partition.cancelled([special(MirrorHID.leftArrow), ordinary()])
    check(ups == [.init(usage: MirrorHID.leftArrow, modifiers: 0)])
    check(forward == [1], "the ordinary cancel still reaches super: \(forward)")
  }

  /// An up without our down is not ours: its down belonged to a keyboard
  /// lifetime that is already gone. It stays swallowed, never forwarded under
  /// the current lease, and must not take an ordinary press with it.
  private func strayUpIsSwallowedNeverForwarded() {
    var partition = MirrorKeyboardPressPartition()
    let (ups, forward) = partition.ended([special(MirrorHID.escape)])
    check(ups.isEmpty, "no down means no up to send")
    check(forward.isEmpty, "a stray special up is swallowed, not forwarded")
    let (mixedUps, mixedForward) = partition.ended([special(MirrorHID.escape), ordinary()])
    check(mixedUps.isEmpty)
    check(mixedForward == [1], "swallowing the stray up keeps the ordinary: \(mixedForward)")
  }

  private func allOrdinarySetReachesUIKit() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([ordinary(), ordinary()])
    check(downs.isEmpty, "nothing is ours to send")
    check(forward == [0, 1], "the whole set reaches super: \(forward)")
    let (ups, endForward) = partition.ended([ordinary()])
    check(ups.isEmpty)
    check(endForward == [0])
  }

  private func allSpecialSetSendsEachOnce() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([special(MirrorHID.escape), special(MirrorHID.tab)])
    check(downs.count == 2, "each special is sent once")
    check(forward.isEmpty, "nothing reaches super: \(forward)")
    let (ups, endForward) = partition.ended([special(MirrorHID.escape), special(MirrorHID.tab)])
    check(ups.count == 2)
    check(endForward.isEmpty)
  }

  /// The up carries the modifiers its down carried, not whatever the up event
  /// happens to hold.
  private func upCarriesDownModifiers() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.escape, modifiers: MirrorHID.command)])
    let (ups, forward) = partition.ended([special(MirrorHID.escape)])
    check(ups == [.init(usage: MirrorHID.escape, modifiers: MirrorHID.command)])
    check(forward.isEmpty)
  }

  private func releaseBalancesHeld() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([
      special(MirrorHID.escape), special(MirrorHID.tab), ordinary(),
    ])
    let released = partition.releaseHeldKeys()
    check(released.count == 2, "one up per held down: \(released)")
    check(Set(released.map(\.usage)) == [MirrorHID.escape, MirrorHID.tab])
    let (ups, forward) = partition.ended([special(MirrorHID.escape)])
    check(ups.isEmpty, "the ledger is empty after release")
    check(forward.isEmpty)
  }

  /// Hardware forward-delete parity with Android's KEYCODE_FORWARD_DEL: usage
  /// 76 partitions as a recognized special, never an ordinary key UIKit keeps.
  private func forwardDeletePartitionsAsSpecial() {
    check(MirrorHID.forwardDelete == 76, "forward delete is HID 0x4C like Android")
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([special(MirrorHID.forwardDelete), ordinary()])
    check(downs == [.init(usage: MirrorHID.forwardDelete, modifiers: 0)], "forward delete is sent once")
    check(forward == [1], "the ordinary press still reaches super: \(forward)")
    let (ups, endForward) = partition.ended([special(MirrorHID.forwardDelete), ordinary()])
    check(ups == [.init(usage: MirrorHID.forwardDelete, modifiers: 0)], "the forward-delete up is sent once")
    check(endForward == [1], "the ordinary release still reaches super: \(endForward)")
  }

  /// Backspace and forward delete are different HID usages, so holding one
  /// never balances the other: each down is sent with its own modifiers and
  /// each up returns the modifiers of its own down, whatever order they end in.
  private func backspaceAndForwardDeleteAreDistinctEdges() {
    check(MirrorHID.backspace == 42, "backspace is HID 0x2A")
    check(MirrorHID.forwardDelete == 76, "forward delete is HID 0x4C")
    check(MirrorHID.backspace != MirrorHID.forwardDelete, "the two deletes are distinct usages")

    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([
      special(MirrorHID.backspace, modifiers: MirrorHID.shift),
      special(MirrorHID.forwardDelete),
    ])
    check(
      downs == [
        .init(usage: MirrorHID.backspace, modifiers: MirrorHID.shift),
        .init(usage: MirrorHID.forwardDelete, modifiers: 0),
      ], "each delete is its own down: \(downs)")
    check(forward.isEmpty)

    let (ups, endForward) = partition.ended([
      special(MirrorHID.forwardDelete, modifiers: MirrorHID.command),
      special(MirrorHID.backspace),
    ])
    check(
      ups == [
        .init(usage: MirrorHID.forwardDelete, modifiers: 0),
        .init(usage: MirrorHID.backspace, modifiers: MirrorHID.shift),
      ], "each up carries its own down's modifiers: \(ups)")
    check(endForward.isEmpty)
    check(partition.releaseHeldKeys().isEmpty, "both deletes are balanced")
  }

  /// The reported bug: a held special key's second down (the hardware
  /// auto-repeat) was sent as another down and rewrote the ledger with the
  /// later modifiers, so the one up carried the wrong ones. A duplicate down
  /// is the same HID edge: nothing is sent and the first down's modifiers
  /// survive until the release.
  private func duplicateDownIsNotASecondEdge() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([
      special(MirrorHID.escape, modifiers: MirrorHID.command),
    ])
    check(downs == [.init(usage: MirrorHID.escape, modifiers: MirrorHID.command)])
    check(forward.isEmpty)

    let (duplicateDowns, duplicateForward) = partition.began([
      special(MirrorHID.escape, modifiers: MirrorHID.shift),
    ])
    check(duplicateDowns.isEmpty, "a duplicate down is not a new edge: \(duplicateDowns)")
    check(duplicateForward.isEmpty, "a recognized duplicate stays consumed: \(duplicateForward)")

    let (ups, endForward) = partition.ended([special(MirrorHID.escape)])
    check(
      ups == [.init(usage: MirrorHID.escape, modifiers: MirrorHID.command)],
      "the up carries the held-down modifiers, not the duplicate's: \(ups)")
    check(endForward.isEmpty)
  }

  /// Two recognized downs for one usage in one set are still one edge: the
  /// first modifiers win and one up follows.
  private func duplicateDownsInOneSetKeepFirstModifiers() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([
      special(MirrorHID.tab, modifiers: 0),
      special(MirrorHID.tab, modifiers: MirrorHID.command),
    ])
    check(downs == [.init(usage: MirrorHID.tab, modifiers: 0)])
    check(forward.isEmpty)

    let (ups, endForward) = partition.ended([
      special(MirrorHID.tab), special(MirrorHID.tab),
    ])
    check(ups == [.init(usage: MirrorHID.tab, modifiers: 0)], "one down, one up: \(ups)")
    check(endForward.isEmpty)
  }

  /// A release after duplicates carries the modifiers the first down carried,
  /// so the session can balance it against the one down it recorded.
  private func releaseAfterDuplicateCarriesOriginalModifiers() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.upArrow, modifiers: MirrorHID.option)])
    _ = partition.began([special(MirrorHID.upArrow, modifiers: MirrorHID.shift)])
    _ = partition.began([special(MirrorHID.upArrow, modifiers: MirrorHID.control)])
    let released = partition.releaseHeldKeys()
    check(
      released == [.init(usage: MirrorHID.upArrow, modifiers: MirrorHID.option)],
      "release carries the first down's modifiers: \(released)")
  }

  /// While the IME owns marked text, every press is UIKit's: Return commits,
  /// arrows pick a candidate and Backspace edits the composition, so the Mac
  /// must see none of them, not even the ordinary keys (which UIKit keeps).
  private func markedBeganLeavesEveryPressToUIKit() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began(
      [special(MirrorHID.returnKey), ordinary(), special(MirrorHID.leftArrow)],
      marked: true)
    check(downs.isEmpty, "the IME owns the keyboard: \(downs)")
    check(forward == [0, 1, 2], "UIKit keeps the whole marked set: \(forward)")
  }

  /// The up of a press UIKit took is UIKit's too: the Mac never saw the down,
  /// so it must never see the up.
  private func markedUpStaysWithUIKit() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.leftArrow)], marked: true)
    let (ups, forward) = partition.ended([special(MirrorHID.leftArrow)])
    check(ups.isEmpty, "no down on the Mac means no up: \(ups)")
    check(forward == [0], "UIKit gets the release of the press it got: \(forward)")
    check(partition.releaseHeldKeys().isEmpty)
  }

  /// A hardware auto-repeat of a press UIKit took stays with UIKit, and the
  /// single release still balances there.
  private func markedRepeatStaysWithUIKit() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.rightArrow)], marked: true)
    let (downs, forward) = partition.began([special(MirrorHID.rightArrow)], marked: true)
    check(downs.isEmpty)
    check(forward == [0])
    let (ups, endForward) = partition.ended([special(MirrorHID.rightArrow)])
    check(ups.isEmpty)
    check(endForward == [0])
  }

  /// The composition may commit while the key is still held: the release is
  /// still the up of the press UIKit took, not a new Mac edge.
  private func markedEndsBeforeReleaseStillForwardsTheUp() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.escape)], marked: true)
    let (ups, forward) = partition.ended([special(MirrorHID.escape)])
    check(ups.isEmpty)
    check(forward == [0], "the forwarded press is remembered past the composition: \(forward)")
  }

  /// A key the Mac already holds stays the Mac's to release even if marked
  /// text starts before the release.
  private func macHeldKeyStillReleasesWhileMarked() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.tab)])
    let (ups, forward) = partition.ended([special(MirrorHID.tab)])
    check(ups == [.init(usage: MirrorHID.tab, modifiers: 0)], "the Mac up is balanced: \(ups)")
    check(forward.isEmpty)
  }

  private func releaseDoesNotBalanceForwardedKeys() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began(
      [special(MirrorHID.returnKey), special(MirrorHID.upArrow)], marked: true)
    check(
      partition.releaseHeldKeys().isEmpty,
      "UIKit's keys are not the Mac's to release")
  }
}

@main
struct MirrorKeyboardPressesProbe {
  static func main() {
    Probe().run()
  }
}
