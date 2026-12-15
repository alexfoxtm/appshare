import Foundation

// Offline probe for the mixed-hardware-key partition in
// MirrorKeyboardPresses.swift: one recognized special key must never swallow
// the rest of its press set. A mixed set (one special + one ordinary) sends
// the special exactly once through `keyHandler` while the ordinary press is
// still forwarded to UIKit, for began, ended and cancelled alike. A held
// special key's auto-repeat is not a second edge: it sends nothing and keeps
// the first down's modifiers until the single release. No view, responder or
// session:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorKeyboardPresses.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorKeyboardPressesProbe.swift \
//     -o /tmp/MirrorKeyboardPressesProbe && /tmp/MirrorKeyboardPressesProbe

private func special(
  _ usage: UInt32, modifiers: UInt32 = 0, isARepeat: Bool = false
) -> MirrorHardwarePress {
  MirrorHardwarePress(usage: usage, modifiers: modifiers, isARepeat: isARepeat)
}

private func ordinary(isARepeat: Bool = false) -> MirrorHardwarePress {
  MirrorHardwarePress(usage: nil, modifiers: 0, isARepeat: isARepeat)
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
    repeatDownIsNotASecondEdge()
    repeatDownInOneSetKeepsFirstModifiers()
    duplicateDownWithoutRepeatKeepsFirstModifiers()
    repeatWithoutHeldDownIsSwallowed()
    ordinaryRepeatStillReachesUIKit()
    releaseAfterRepeatCarriesOriginalModifiers()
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

  /// The reported bug: a held special key's auto-repeat was sent as another
  /// down and rewrote the ledger with the repeat's modifiers, so the one up
  /// carried the wrong ones. A repeat is the same HID edge: nothing is sent
  /// and the first down's modifiers survive until the release.
  private func repeatDownIsNotASecondEdge() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([
      special(MirrorHID.escape, modifiers: MirrorHID.command),
    ])
    check(downs == [.init(usage: MirrorHID.escape, modifiers: MirrorHID.command)])
    check(forward.isEmpty)

    let (repeatDowns, repeatForward) = partition.began([
      special(MirrorHID.escape, modifiers: MirrorHID.shift, isARepeat: true),
    ])
    check(repeatDowns.isEmpty, "a repeat is not a new down: \(repeatDowns)")
    check(repeatForward.isEmpty, "a recognized repeat stays consumed: \(repeatForward)")

    let (ups, endForward) = partition.ended([special(MirrorHID.escape)])
    check(
      ups == [.init(usage: MirrorHID.escape, modifiers: MirrorHID.command)],
      "the up carries the held-down modifiers, not the repeat's: \(ups)")
    check(endForward.isEmpty)
  }

  /// Two recognized downs for one usage in one set are still one edge even
  /// without the repeat flag: the first modifiers win and one up follows.
  private func repeatDownInOneSetKeepsFirstModifiers() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([
      special(MirrorHID.tab, modifiers: 0),
      special(MirrorHID.tab, modifiers: MirrorHID.command, isARepeat: true),
    ])
    check(downs == [.init(usage: MirrorHID.tab, modifiers: 0)])
    check(forward.isEmpty)

    let (ups, endForward) = partition.ended([
      special(MirrorHID.tab), special(MirrorHID.tab),
    ])
    check(ups == [.init(usage: MirrorHID.tab, modifiers: 0)], "one down, one up: \(ups)")
    check(endForward.isEmpty)
  }

  private func duplicateDownWithoutRepeatKeepsFirstModifiers() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.downArrow, modifiers: MirrorHID.option)])
    let (downs, forward) = partition.began([
      special(MirrorHID.downArrow, modifiers: MirrorHID.control),
    ])
    check(downs.isEmpty, "a second down for a held usage is not a new edge: \(downs)")
    check(forward.isEmpty)

    let (ups, endForward) = partition.ended([special(MirrorHID.downArrow)])
    check(
      ups == [.init(usage: MirrorHID.downArrow, modifiers: MirrorHID.option)],
      "the original down's modifiers are preserved: \(ups)")
    check(endForward.isEmpty)
  }

  /// A repeat with no held down belongs to a keyboard lifetime that is gone:
  /// like a stray up, it is swallowed and never re-sent.
  private func repeatWithoutHeldDownIsSwallowed() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([
      special(MirrorHID.leftArrow, isARepeat: true),
    ])
    check(downs.isEmpty, "a repeat without our down sends nothing: \(downs)")
    check(forward.isEmpty, "a recognized repeat is consumed, not forwarded")

    let (ups, endForward) = partition.ended([special(MirrorHID.leftArrow)])
    check(ups.isEmpty, "no down means no up to send")
    check(endForward.isEmpty)
  }

  /// Ordinary keys are UIKit's, repeats included: the IME owns their repeat.
  private func ordinaryRepeatStillReachesUIKit() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([ordinary(isARepeat: true)])
    check(downs.isEmpty)
    check(forward == [0], "an ordinary repeat still reaches super: \(forward)")
  }

  /// A release after repeats carries the modifiers the first down carried, so
  /// the session can balance it against the one down it recorded.
  private func releaseAfterRepeatCarriesOriginalModifiers() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([special(MirrorHID.upArrow, modifiers: MirrorHID.option)])
    _ = partition.began([
      special(MirrorHID.upArrow, modifiers: MirrorHID.shift, isARepeat: true),
    ])
    _ = partition.began([special(MirrorHID.upArrow, modifiers: MirrorHID.control)])
    let released = partition.releaseHeldKeys()
    check(
      released == [.init(usage: MirrorHID.upArrow, modifiers: MirrorHID.option)],
      "release carries the first down's modifiers: \(released)")
  }
}

@main
struct MirrorKeyboardPressesProbe {
  static func main() {
    Probe().run()
  }
}
