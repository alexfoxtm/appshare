import Foundation

// Offline probe for the hardware-key rule in MirrorKeyboardPresses.swift:
// which presses the bridge sends as HID edges (the fixed special set, and any
// non-modifier key while Command or Control is held), which stay with UIKit
// (typing, shift case, option accents, modifier keys themselves), and how one
// press set is partitioned. A mixed set (one special + one ordinary) sends the
// special exactly once through `keyHandler` while the ordinary press is still
// forwarded to UIKit, for began, ended and cancelled alike. No view, responder
// or session:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorKeyboardPresses.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorKeyboardPressesProbe.swift \
//     -o /tmp/MirrorKeyboardPressesProbe && /tmp/MirrorKeyboardPressesProbe

private func key(_ rawUsage: UInt16, modifiers: UInt32 = 0, modifier: Bool = false)
  -> MirrorHardwarePress
{
  MirrorHardwarePress(rawUsage: rawUsage, modifiers: modifiers, isModifier: modifier)
}

/// A plain letter: no special usage, no chord modifier, so UIKit types it.
private func ordinary() -> MirrorHardwarePress {
  key(0x04)
}

private let command = MirrorHID.command
private let control = MirrorHID.control
private let shift = MirrorHID.shift
private let option = MirrorHID.option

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
    navigationAndFunctionKeysAreSent()
    chordKeysAreSentWithTheirModifiers()
    upAfterModifierReleasedStillBalances()
    modifierKeysAreNeverSentAsUsages()
    shiftAndOptionStayWithUIKit()
    capsLockIsTypingNotAChord()
    duplicateChordDownIsNotASecondEdge()
    markedBeganLeavesEveryPressToUIKit()
    markedUpStaysWithUIKit()
    markedRepeatStaysWithUIKit()
    markedEndsBeforeReleaseStillForwardsTheUp()
    macHeldKeyStillReleasesWhileMarked()
    releaseDoesNotBalanceForwardedKeys()
    missedUpDoesNotSwallowTheNextPress()
    onlyANewPressTakesControl()
    aCancelIsNotALift()
    print("MIRROR KEYBOARD PRESSES PROBE: \(checks) assertions passed")
  }

  /// A key held through a handover keeps repeating; only a fresh press counts.
  private func onlyANewPressTakesControl() {
    var edges = MirrorKeyEdges()
    check(edges.began(0x04, at: 10), "a fresh press counts")
    check(!edges.began(0x04, at: 10.5), "its first repeat does not")
    var time = 10.5
    for _ in 0..<200 {
      time += 0.05
      check(!edges.began(0x04, at: time), "a held key never counts again")
    }
    check(edges.began(0x05, at: time), "another key does")
    edges.ended(0x04)
    check(edges.began(0x04, at: time + 0.05), "released and pressed again counts")
    check(edges.began(0x04, at: time + 3), "a lost release does not mute the key for good")
    check(!edges.began(0xE3, at: 0) && !edges.began(0, at: 0), "a modifier or no key never counts")
  }

  /// A cancel is not a lift: UIKit cancels a held key when its field gives up
  /// focus and can still repeat it, so a repeat after the cancel must look
  /// held. Only a real end lets the next press count.
  private func aCancelIsNotALift() {
    var edges = MirrorKeyEdges()
    check(edges.press(0x04, phase: .began, at: 10), "a fresh press counts")
    check(!edges.press(0x04, phase: .cancelled, at: 10.2), "a cancel never counts")
    check(!edges.press(0x04, phase: .began, at: 10.4), "a repeat after a cancel still looks held")
    check(!edges.press(0x04, phase: .ended, at: 10.6), "an end counts nothing")
    check(edges.press(0x04, phase: .began, at: 10.8), "a real lift clears the record")
    check(!edges.press(0xE3, phase: .began, at: 0), "a modifier never counts")
  }

  /// The reported bug: one special key set `handled` for the whole set, so a
  /// simultaneous ordinary key never reached UIKit.
  private func mixedBeganForwardsOrdinaryAndSendsSpecialOnce() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([key(41), ordinary()])
    check(downs == [.init(usage: 41, modifiers: 0)], "the special is sent once")
    check(forward == [1], "the ordinary press still reaches super: \(forward)")
  }

  private func beganOrderDoesNotMatter() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([ordinary(), key(43)])
    check(downs == [.init(usage: 43, modifiers: 0)])
    check(forward == [0], "the ordinary press still reaches super: \(forward)")
  }

  private func mixedEndedForwardsOrdinaryAndSendsSpecialOnce() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(41)])
    let (ups, forward) = partition.ended([key(41), ordinary()])
    check(ups == [.init(usage: 41, modifiers: 0)], "the special up is sent once")
    check(forward == [1], "the ordinary release still reaches super: \(forward)")
  }

  private func mixedCancelledForwardsOrdinaryAndSendsSpecialOnce() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(80)])
    let (ups, forward) = partition.cancelled([key(80), ordinary()])
    check(ups == [.init(usage: 80, modifiers: 0)])
    check(forward == [1], "the ordinary cancel still reaches super: \(forward)")
  }

  /// An up without our down is not ours: its down belonged to a keyboard
  /// lifetime that is already gone. It stays swallowed, never forwarded under
  /// the current lease, and must not take an ordinary press with it.
  private func strayUpIsSwallowedNeverForwarded() {
    var partition = MirrorKeyboardPressPartition()
    let (ups, forward) = partition.ended([key(41)])
    check(ups.isEmpty, "no down means no up to send")
    check(forward.isEmpty, "a stray special up is swallowed, not forwarded")
    let (mixedUps, mixedForward) = partition.ended([key(41), ordinary()])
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
    let (downs, forward) = partition.began([key(41), key(43)])
    check(downs.count == 2, "each special is sent once")
    check(forward.isEmpty, "nothing reaches super: \(forward)")
    let (ups, endForward) = partition.ended([key(41), key(43)])
    check(ups.count == 2)
    check(endForward.isEmpty)
  }

  /// The up carries the modifiers its down carried, not whatever the up event
  /// happens to hold.
  private func upCarriesDownModifiers() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(41, modifiers: command)])
    let (ups, forward) = partition.ended([key(41)])
    check(ups == [.init(usage: 41, modifiers: command)])
    check(forward.isEmpty)
  }

  private func releaseBalancesHeld() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(41), key(43), ordinary()])
    let released = partition.releaseHeldKeys()
    check(released.count == 2, "one up per held down: \(released)")
    check(Set(released.map(\.usage)) == [41, 43])
    let (ups, forward) = partition.ended([key(41)])
    check(ups.isEmpty, "the ledger is empty after release")
    check(forward.isEmpty)
  }

  /// Hardware forward-delete parity with Android's KEYCODE_FORWARD_DEL: usage
  /// 76 partitions as a recognized special, never an ordinary key UIKit keeps.
  private func forwardDeletePartitionsAsSpecial() {
    check(MirrorHID.forwardDelete == 76, "forward delete is HID 0x4C like Android")
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([key(76), ordinary()])
    check(downs == [.init(usage: 76, modifiers: 0)], "forward delete is sent once")
    check(forward == [1], "the ordinary press still reaches super: \(forward)")
    let (ups, endForward) = partition.ended([key(76), ordinary()])
    check(ups == [.init(usage: 76, modifiers: 0)], "the forward-delete up is sent once")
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
      key(42, modifiers: shift),
      key(76),
    ])
    check(
      downs == [
        .init(usage: 42, modifiers: shift),
        .init(usage: 76, modifiers: 0),
      ], "each delete is its own down: \(downs)")
    check(forward.isEmpty)

    let (ups, endForward) = partition.ended([
      key(76, modifiers: command),
      key(42),
    ])
    check(
      ups == [
        .init(usage: 76, modifiers: 0),
        .init(usage: 42, modifiers: shift),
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
    let (downs, forward) = partition.began([key(41, modifiers: command)])
    check(downs == [.init(usage: 41, modifiers: command)])
    check(forward.isEmpty)

    let (duplicateDowns, duplicateForward) = partition.began([key(41, modifiers: shift)])
    check(duplicateDowns.isEmpty, "a duplicate down is not a new edge: \(duplicateDowns)")
    check(duplicateForward.isEmpty, "a recognized duplicate stays consumed: \(duplicateForward)")

    let (ups, endForward) = partition.ended([key(41)])
    check(
      ups == [.init(usage: 41, modifiers: command)],
      "the up carries the held-down modifiers, not the duplicate's: \(ups)")
    check(endForward.isEmpty)
  }

  /// Two recognized downs for one usage in one set are still one edge: the
  /// first modifiers win and one up follows.
  private func duplicateDownsInOneSetKeepFirstModifiers() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([
      key(43, modifiers: 0),
      key(43, modifiers: command),
    ])
    check(downs == [.init(usage: 43, modifiers: 0)])
    check(forward.isEmpty)

    let (ups, endForward) = partition.ended([key(43), key(43)])
    check(ups == [.init(usage: 43, modifiers: 0)], "one down, one up: \(ups)")
    check(endForward.isEmpty)
  }

  /// A release after duplicates carries the modifiers the first down carried,
  /// so the session can balance it against the one down it recorded.
  private func releaseAfterDuplicateCarriesOriginalModifiers() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(82, modifiers: option)])
    _ = partition.began([key(82, modifiers: shift)])
    _ = partition.began([key(82, modifiers: control)])
    let released = partition.releaseHeldKeys()
    check(
      released == [.init(usage: 82, modifiers: option)],
      "release carries the first down's modifiers: \(released)")
  }

  /// Home, End, Page Up/Down and F1-F12 are Mac keys with no text of their
  /// own: the iPad delivers them and UIKit would swallow them, so they go out
  /// as HID edges like the arrows.
  private func navigationAndFunctionKeysAreSent() {
    for usage in [UInt16(74), 77, 75, 78, 58, 69] {
      check(MirrorHardwareKeys.specialUsages.contains(usage), "\(usage) is sent")
      var partition = MirrorKeyboardPressPartition()
      let (downs, forward) = partition.began([key(usage)])
      check(downs == [.init(usage: UInt32(usage), modifiers: 0)], "\(usage) down")
      check(forward.isEmpty, "\(usage) is consumed")
      let (ups, _) = partition.ended([key(usage)])
      check(ups == [.init(usage: UInt32(usage), modifiers: 0)], "\(usage) up")
    }
  }

  /// Command or Control makes any other non-modifier key a Mac shortcut, sent
  /// as one HID edge pair with the modifier bits. The key is consumed, so the
  /// same press can never also arrive as text.
  private func chordKeysAreSentWithTheirModifiers() {
    for modifiers in [command, control, command | shift, control | option] {
      var partition = MirrorKeyboardPressPartition()
      let (downs, forward) = partition.began([key(0x06, modifiers: modifiers)])
      check(downs == [.init(usage: 6, modifiers: modifiers)], "C with \(modifiers) is sent")
      check(forward.isEmpty, "a chord is consumed")
      let (ups, endForward) = partition.ended([key(0x06, modifiers: 0)])
      check(ups == [.init(usage: 6, modifiers: modifiers)], "the up keeps the down's bits")
      check(endForward.isEmpty)
      check(partition.releaseHeldKeys().isEmpty)
    }
  }

  /// The modifiers may be released before the key: the up is still ours and
  /// balances the down, so the Mac never keeps a key that the phone let go.
  private func upAfterModifierReleasedStillBalances() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(0x19, modifiers: command)])
    let (ups, forward) = partition.ended([key(0x19, modifiers: 0)])
    check(ups == [.init(usage: 0x19, modifiers: command)], "balanced after the modifier: \(ups)")
    check(forward.isEmpty, "the chord's up never falls through to UIKit")
    check(partition.releaseHeldKeys().isEmpty)
  }

  /// A modifier's own press is UIKit's: it carries no usage, even while
  /// another modifier is held, so it can never be left down on the Mac.
  private func modifierKeysAreNeverSentAsUsages() {
    for raw in UInt16(0xE0)...UInt16(0xE7) {
      check(MirrorHardwareKeys.isModifierKey(raw), "\(raw) is a modifier")
      var partition = MirrorKeyboardPressPartition()
      let (downs, forward) = partition.began([key(raw, modifiers: command, modifier: true)])
      check(downs.isEmpty, "a modifier is never a HID usage")
      check(forward == [0], "the modifier press reaches UIKit")
      let (ups, endForward) = partition.ended([key(raw, modifier: true)])
      check(ups.isEmpty)
      check(endForward == [0])
    }
  }

  /// Shift and Option are text: shift carries case, option composes accents and
  /// dead keys. Forwarding keeps what UIKit does with them; the text path sends
  /// the finished characters with no flags.
  private func shiftAndOptionStayWithUIKit() {
    for modifiers in [shift, option, shift | option, 0] {
      var partition = MirrorKeyboardPressPartition()
      let (downs, forward) = partition.began([key(0x04, modifiers: modifiers)])
      check(downs.isEmpty, "typing stays with UIKit: \(modifiers)")
      check(forward == [0])
      let (ups, endForward) = partition.ended([key(0x04, modifiers: modifiers)])
      check(ups.isEmpty)
      check(endForward == [0])
    }
  }

  /// Caps Lock is the phone's typing state, applied to the text UIKit inserts;
  /// it is not a Mac chord even with Command held.
  private func capsLockIsTypingNotAChord() {
    check(MirrorHardwareKeys.capsLock == 57)
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began([key(57, modifiers: command)])
    check(downs.isEmpty)
    check(forward == [0])
  }

  private func duplicateChordDownIsNotASecondEdge() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(0x06, modifiers: command)])
    let (downs, _) = partition.began([key(0x06, modifiers: command)])
    check(downs.isEmpty, "the held chord repeats nothing")
    let (ups, _) = partition.ended([key(0x06)])
    check(ups == [.init(usage: 6, modifiers: command)])
  }

  /// While the IME owns marked text, every press is UIKit's: Return commits,
  /// arrows pick a candidate and Backspace edits the composition, so the Mac
  /// must see none of them, not even the ordinary keys (which UIKit keeps).
  private func markedBeganLeavesEveryPressToUIKit() {
    var partition = MirrorKeyboardPressPartition()
    let (downs, forward) = partition.began(
      [key(40), ordinary(), key(80)], marked: true)
    check(downs.isEmpty, "the IME owns the keyboard: \(downs)")
    check(forward == [0, 1, 2], "UIKit keeps the whole marked set: \(forward)")
  }

  /// The up of a press UIKit took is UIKit's too: the Mac never saw the down,
  /// so it must never see the up.
  private func markedUpStaysWithUIKit() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(80)], marked: true)
    let (ups, forward) = partition.ended([key(80)])
    check(ups.isEmpty, "no down on the Mac means no up: \(ups)")
    check(forward == [0], "UIKit gets the release of the press it got: \(forward)")
    check(partition.releaseHeldKeys().isEmpty)
  }

  /// A hardware auto-repeat of a press UIKit took stays with UIKit, and the
  /// single release still balances there.
  private func markedRepeatStaysWithUIKit() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(79)], marked: true)
    let (downs, forward) = partition.began([key(79)], marked: true)
    check(downs.isEmpty)
    check(forward == [0])
    let (ups, endForward) = partition.ended([key(79)])
    check(ups.isEmpty)
    check(endForward == [0])
  }

  /// The composition may commit while the key is still held: the release is
  /// still the up of the press UIKit took, not a new Mac edge.
  private func markedEndsBeforeReleaseStillForwardsTheUp() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(41)], marked: true)
    let (ups, forward) = partition.ended([key(41)])
    check(ups.isEmpty)
    check(forward == [0], "the forwarded press is remembered past the composition: \(forward)")
  }

  /// A key the Mac already holds stays the Mac's to release even if marked
  /// text starts before the release.
  private func macHeldKeyStillReleasesWhileMarked() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(43)])
    let (ups, forward) = partition.ended([key(43)])
    check(ups == [.init(usage: 43, modifiers: 0)], "the Mac up is balanced: \(ups)")
    check(forward.isEmpty)
  }

  private func releaseDoesNotBalanceForwardedKeys() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(40), key(82)], marked: true)
    check(
      partition.releaseHeldKeys().isEmpty,
      "UIKit's keys are not the Mac's to release")
  }

  /// UIKit can lose the up of a forwarded key when the first responder
  /// changes. Once nothing is marked, the next press of that key is the Mac's
  /// again instead of being swallowed forever.
  private func missedUpDoesNotSwallowTheNextPress() {
    var partition = MirrorKeyboardPressPartition()
    _ = partition.began([key(41)], marked: true)
    let (downs, forward) = partition.began([key(41)])
    check(downs == [.init(usage: 41, modifiers: 0)], "the next press is sent: \(downs)")
    check(forward.isEmpty)
    let (ups, _) = partition.ended([key(41)])
    check(ups == [.init(usage: 41, modifiers: 0)], "and balanced: \(ups)")
  }
}

@main
struct MirrorKeyboardPressesProbe {
  static func main() {
    Probe().run()
  }
}
