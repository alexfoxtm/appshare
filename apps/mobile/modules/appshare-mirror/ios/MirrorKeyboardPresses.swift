import Foundation

/// One hardware key press, described without UIKit so the set-partition rule
/// stays testable offline. `rawUsage` is the USB HID usage of the physical key
/// (UIKeyboardHIDUsage's raw value), `modifiers` rides the down in MirrorHID's
/// modifier field, and `isModifier` marks a modifier key's own press, which is
/// never sent as a usage.
struct MirrorHardwarePress: Equatable {
  let rawUsage: UInt16
  let modifiers: UInt32
  let isModifier: Bool

  init(rawUsage: UInt16, modifiers: UInt32, isModifier: Bool = false) {
    self.rawUsage = rawUsage
    self.modifiers = modifiers
    self.isModifier = isModifier
  }
}

/// Which hardware presses the mirror sends as HID edges instead of leaving to
/// UIKit. `specialUsages` are keys with no text of their own (editing,
/// navigation, function keys); command or control turns any other non-modifier
/// key into a Mac shortcut. Shift and option stay with UIKit, which carries
/// case, accents and dead keys through the text path.
enum MirrorHardwareKeys {
  /// Return, Escape, Backspace, Tab, F1...F12, Home, End, Page Up/Down,
  /// forward Delete and the four arrows, by USB HID usage. The Mac's own key
  /// table answers every one.
  static let specialUsages: Set<UInt16> = {
    var usages: Set<UInt16> = [40, 41, 42, 43, 74, 75, 76, 77, 78, 79, 80, 81, 82]
    usages.formUnion(UInt16(58)...UInt16(69))
    return usages
  }()

  /// Caps Lock is typing state, not a Mac key: UIKit applies it to the text it
  /// inserts, so its own press is never turned into a chord.
  static let capsLock: UInt16 = 57

  /// Whether the usage is a modifier key's own edge (HID 0xE0...0xE7). UIKit
  /// keeps those for text composition; the mirror sends modifiers only as bits
  /// on another key's event, never as a usage.
  static func isModifierKey(_ rawUsage: UInt16) -> Bool {
    (0xE0...0xE7).contains(rawUsage)
  }

  /// Whether these bits make a press a Mac shortcut. Command and control do;
  /// shift and option compose text instead.
  static func isChord(_ modifiers: UInt32) -> Bool {
    modifiers & (MirrorHID.command | MirrorHID.control) != 0
  }

  /// The HID usage this press sends, or nil when UIKit keeps it.
  static func usage(for press: MirrorHardwarePress) -> UInt32? {
    guard press.rawUsage != 0, !press.isModifier else { return nil }
    if specialUsages.contains(press.rawUsage) { return UInt32(press.rawUsage) }
    guard press.rawUsage != capsLock, isChord(press.modifiers) else { return nil }
    return UInt32(press.rawUsage)
  }
}

/// One UIKit press phase. `cancelled` is not a lift: UIKit cancels a held key
/// when its field gives up focus and can still repeat it to the next
/// responder, so the edge record must survive a cancel.
enum MirrorPressPhase {
  case began, ended, cancelled
}

/// Tells a key just pressed from one a finger never lifted, so a key held
/// through a handover cannot take control back. UIKit may repeat the began of a
/// held key, and may lose its end when the first responder changes, so a key
/// with no end counts as held only while its repeats keep coming.
struct MirrorKeyEdges {
  /// Longer than the longest delay before a key starts to repeat.
  static let repeatWindow: TimeInterval = 2.5

  private var lastBegan: [UInt16: TimeInterval] = [:]

  /// Whether this is a new press of a key that is not a modifier, for one
  /// UIKit phase. Only `ended` clears the record: see `MirrorPressPhase`.
  mutating func press(_ rawUsage: UInt16, phase: MirrorPressPhase, at time: TimeInterval) -> Bool {
    switch phase {
    case .began: return began(rawUsage, at: time)
    case .ended: ended(rawUsage); return false
    case .cancelled: return false
    }
  }

  /// Whether this is a new press of a key that is not a modifier.
  mutating func began(_ rawUsage: UInt16, at time: TimeInterval) -> Bool {
    guard rawUsage != 0, !MirrorHardwareKeys.isModifierKey(rawUsage) else { return false }
    let last = lastBegan.updateValue(time, forKey: rawUsage)
    return last.map { time - $0 > Self.repeatWindow } ?? true
  }

  mutating func ended(_ rawUsage: UInt16) {
    lastBegan[rawUsage] = nil
  }
}

/// Splits one hardware press set into the presses this bridge consumes and
/// the presses UIKit must still see, while balancing the held-key ledger.
///
/// One recognized special key must never swallow the rest of its set: a mixed
/// set (one special + one ordinary) sends the special exactly once and still
/// forwards the ordinary press to UIKit.
///
/// A press is ours on the way down by what it is (a special key, or a chord
/// while command or control is held) and on the way up by the ledger: the
/// modifiers may be released before the key, so an up whose down went out is
/// always balanced with the modifiers its down carried. An up without our down
/// is swallowed for a special key (its down belonged to a keyboard lifetime
/// that is already gone) and forwarded for an ordinary one.
struct MirrorKeyboardPressPartition {
  private var held: [UInt32: UInt32] = [:]
  /// Recognized presses whose down went to UIKit while marked text owned the
  /// keyboard. Their repeats and their up belong to UIKit too: the Mac never
  /// saw that down, so it must never see an up for it. A record outlives its
  /// up only when UIKit lost it; the next unmarked press clears it.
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
      guard let usage = MirrorHardwareKeys.usage(for: press) else {
        forward.append(index)
        continue
      }
      // One held edge per usage. A second down for a key already held (a
      // hardware auto-repeat or a duplicate in one set) is the same HID edge:
      // the host is already down. The first down's modifiers stay until the
      // one release balances it, so a duplicate never rewrites the ledger.
      if held[usage] != nil { continue }
      if marked {
        forwarded.insert(usage)
        forward.append(index)
        continue
      }
      // Nothing is marked, so this is a fresh Mac press even if UIKit lost the
      // up of an earlier one: clear the stale record instead of swallowing it.
      forwarded.remove(usage)
      held[usage] = press.modifiers
      downs.append(Down(usage: usage, modifiers: press.modifiers))
    }
    return (downs, forward)
  }

  /// Balances the recognized ups against their downs. An up without our down
  /// is swallowed for a special key (handled, but neither sent nor forwarded)
  /// and forwarded for an ordinary one. An up for a press UIKit took while
  /// marked is UIKit's, so it is forwarded, never sent.
  mutating func ended(_ presses: [MirrorHardwarePress]) -> (ups: [Up], forward: [Int]) {
    balance(presses)
  }

  /// Cancels the recognized presses out of the ledger, balancing the ones
  /// still held. As with `ended`, ordinary presses and presses UIKit took are
  /// forwarded.
  mutating func cancelled(_ presses: [MirrorHardwarePress]) -> (ups: [Up], forward: [Int]) {
    balance(presses)
  }

  private mutating func balance(
    _ presses: [MirrorHardwarePress]
  ) -> (ups: [Up], forward: [Int]) {
    var ups: [Up] = []
    var forward: [Int] = []
    for (index, press) in presses.enumerated() {
      let usage = UInt32(press.rawUsage)
      if press.rawUsage == 0 || press.isModifier {
        forward.append(index)
        continue
      }
      if forwarded.remove(usage) != nil {
        forward.append(index)
        continue
      }
      if let modifiers = held.removeValue(forKey: usage) {
        ups.append(Up(usage: usage, modifiers: modifiers))
      } else if MirrorHardwareKeys.specialUsages.contains(press.rawUsage) {
        continue
      } else {
        forward.append(index)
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
