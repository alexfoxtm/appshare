import Foundation

/// One hardware key press, described without UIKit so the set-partition rule
/// stays testable offline. `usage` is the HID usage this bridge recognizes
/// (nil for an ordinary typing key UIKit must keep for the IME); `modifiers`
/// rides the down in MirrorHID's modifier field.
struct MirrorHardwarePress: Equatable {
  let usage: UInt32?
  let modifiers: UInt32
}

/// Splits one hardware press set into the presses this bridge consumes and
/// the presses UIKit must still see, while balancing the held-key ledger.
///
/// One recognized special key must never swallow the rest of its set: a mixed
/// set (one special + one ordinary) sends the special exactly once and still
/// forwards the ordinary press to UIKit. An up without our down is swallowed,
/// never forwarded under the current lease: its down belonged to a keyboard
/// lifetime that is already gone.
struct MirrorKeyboardPressPartition {
  private var held: [UInt32: UInt32] = [:]
  /// Recognized presses whose down went to UIKit while marked text owned the
  /// keyboard. Their repeats and their up belong to UIKit too: the Mac never
  /// saw that down, so it must never see an up for it.
  private var forwarded: Set<UInt32> = []

  /// A down the bridge consumes: send it once through `keyHandler`.
  struct Down: Equatable {
    let usage: UInt32
    let modifiers: UInt32
  }

  /// An up the bridge consumes: send it once through `keyHandler`, carrying
  /// the modifiers its down carried.
  struct Up: Equatable {
    let usage: UInt32
    let modifiers: UInt32
  }

  /// Records the recognized downs and names, by index, the presses UIKit
  /// must still see. With `marked` text the IME owns the keyboard: Return
  /// commits, arrows pick a candidate and Backspace edits the composition, so
  /// UIKit gets the press and the Mac sees nothing for it.
  mutating func began(
    _ presses: [MirrorHardwarePress], marked: Bool = false
  ) -> (downs: [Down], forward: [Int]) {
    var downs: [Down] = []
    var forward: [Int] = []
    for (index, press) in presses.enumerated() {
      guard let usage = press.usage else {
        forward.append(index)
        continue
      }
      // One held edge per usage. A second down for a key already held (a
      // hardware auto-repeat or a duplicate in one set) is the same HID edge:
      // the host is already down. The first down's modifiers stay until the
      // one release balances it, so a duplicate never rewrites the ledger.
      if held[usage] != nil { continue }
      if marked || forwarded.contains(usage) {
        forwarded.insert(usage)
        forward.append(index)
        continue
      }
      held[usage] = press.modifiers
      downs.append(Down(usage: usage, modifiers: press.modifiers))
    }
    return (downs, forward)
  }

  /// Balances the recognized ups against their downs. An up without our down
  /// is swallowed: handled, but neither sent nor forwarded. An up for a press
  /// UIKit took while marked is UIKit's, so it is forwarded, never sent.
  mutating func ended(_ presses: [MirrorHardwarePress]) -> (ups: [Up], forward: [Int]) {
    var ups: [Up] = []
    var forward: [Int] = []
    for (index, press) in presses.enumerated() {
      guard let usage = press.usage else {
        forward.append(index)
        continue
      }
      if forwarded.remove(usage) != nil {
        forward.append(index)
        continue
      }
      guard let modifiers = held.removeValue(forKey: usage) else { continue }
      ups.append(Up(usage: usage, modifiers: modifiers))
    }
    return (ups, forward)
  }

  /// Cancels the recognized presses out of the ledger, balancing the ones
  /// still held. As with `ended`, only ordinary presses and presses UIKit took
  /// are forwarded.
  mutating func cancelled(_ presses: [MirrorHardwarePress]) -> (ups: [Up], forward: [Int]) {
    var ups: [Up] = []
    var forward: [Int] = []
    for (index, press) in presses.enumerated() {
      guard let usage = press.usage else {
        forward.append(index)
        continue
      }
      if forwarded.remove(usage) != nil {
        forward.append(index)
        continue
      }
      if let modifiers = held.removeValue(forKey: usage) {
        ups.append(Up(usage: usage, modifiers: modifiers))
      }
    }
    return (ups, forward)
  }

  /// Balances every key still held for the Mac, without touching the
  /// composition. Keys UIKit took while marked are not the Mac's to release.
  /// The caller sends the ups while the keyboard lifetime that carried the
  /// downs is still current.
  mutating func releaseHeldKeys() -> [Up] {
    let heldKeys = held
    held.removeAll()
    return heldKeys.map { Up(usage: $0.key, modifiers: $0.value) }
  }
}
