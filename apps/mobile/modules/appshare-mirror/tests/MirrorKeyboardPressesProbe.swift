import Foundation

// Offline probe for the mixed-hardware-key partition in
// MirrorKeyboardPresses.swift: one recognized special key must never swallow
// the rest of its press set. A mixed set (one special + one ordinary) sends
// the special exactly once through `keyHandler` while the ordinary press is
// still forwarded to UIKit, for began, ended and cancelled alike. No view,
// responder or session:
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
}

@main
struct MirrorKeyboardPressesProbe {
  static func main() {
    Probe().run()
  }
}
