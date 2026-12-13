import Foundation

/// The viewer's sound and microphone consent identities for a Mirror.
///
/// Two independent, default-off features of one foreground whole-display
/// picture: hearing the Mac's sound after an explicit Listen, and sending
/// this device's microphone to exactly one app the Mac confirmed. Nothing
/// here plays, captures, prompts or opens a socket; the policy in
/// `MirrorAudioDecision.swift` turns observations into effects for a
/// platform adapter. The Mac half of the contract is
/// `secondary/mac-sound/CONTRACT.md`.

/// One active Mirror owner, captured whole at every check.
///
/// `epoch` is the connection owner, `focusId` the route focus, `display`
/// the Mirror display and `picture` the traveling grant. A window share
/// carries a window id and is never a media owner: sound and microphone
/// exist only for the whole-display picture.
struct MirrorAudioOwner: Equatable {
  let epoch: Int
  let focusId: String
  let display: String
  let picture: MirrorPictureGrantTag

  var isFullDisplay: Bool { picture.windowId == nil && picture.request == nil }

  /// The exact shape a media consent can bind to: one full-display picture
  /// with its scope, the display it shows, a route focus and the same
  /// connection epoch the picture was admitted under. Any change to one
  /// field retires the consent.
  var isBindable: Bool {
    isFullDisplay && !focusId.isEmpty && epoch > 0 && epoch == picture.owner
      && display != picture.scope
      && MirrorAudioIdentity.isNonzeroUUID(display)
      && MirrorAudioIdentity.isNonzeroUUID(picture.scope)
  }
}

/// Lowercase canonical nonzero UUIDs, the host's `ScopedField.validToken`
/// rule. Local so this layer has no wire dependency.
enum MirrorAudioIdentity {
  static let zeroUUID = "00000000-0000-0000-0000-000000000000"

  static func isNonzeroUUID(_ token: String) -> Bool {
    guard token.count == 36, token == token.lowercased(), let parsed = UUID(uuidString: token)
    else { return false }
    return parsed.uuidString.lowercased() == token && token != zeroUUID
  }
}

/// The Mac's sound offer for this picture: kind 2 `scopedAudio` G. A new
/// grant is a new G even on an unchanged picture, so the token is part of
/// every binding and a Listen never carries an old one forward.
struct MirrorSoundGrant: Equatable {
  let token: String
  let display: String
  let picture: MirrorPictureGrantTag

  var isValid: Bool {
    MirrorAudioIdentity.isNonzeroUUID(token) && MirrorAudioIdentity.isNonzeroUUID(display)
      && token != display && token != picture.scope
  }
}

/// One confirmed receiving app on the Mac: the name and bundle identify the
/// app, the pid the running instance and the launch stamp that instance's
/// launch. A relaunch is a new recipient, never a rebound old one.
struct MirrorMicRecipient: Equatable {
  let name: String
  let bundleID: String
  let launchID: String
  let pid: Int32

  var isValid: Bool {
    !name.isEmpty && !bundleID.isEmpty && pid > 0
      && MirrorAudioIdentity.isNonzeroUUID(launchID)
  }
}

/// The Mac's microphone offer for this picture: kind 2 `microphone` and
/// `scopedMic` M, bound to one receiving app. Sound and microphone carry
/// different tokens and never imply each other.
struct MirrorMicGrant: Equatable {
  let token: String
  let display: String
  let picture: MirrorPictureGrantTag
  let recipient: MirrorMicRecipient

  var isValid: Bool {
    MirrorAudioIdentity.isNonzeroUUID(token) && MirrorAudioIdentity.isNonzeroUUID(display)
      && recipient.isValid && token != display && token != picture.scope && token != recipient.launchID
  }
}

/// What the OS says about microphone permission. Only `.undetermined` may
/// be asked, and only from the Share Microphone tap; every other value is
/// read, and denied, restricted or unknown stays silent.
enum MirrorMicPermission: Equatable {
  case undetermined
  case granted
  case denied
  case restricted
  case unknown
}

/// Local readiness before a microphone arm. A busy device, a missing codec
/// or another route stays silent instead of displacing a sender.
enum MirrorMicAvailability: Equatable {
  case available
  case busy
  case missingCodec
  case otherDevice
  case unknown
}

/// The scoped microphone state from kind 16 for one grant and arm. `inUse`
/// is the Mac's proof that the pinned app reads the input; an unknown grant
/// or arm is another device or an old arm and never counts as demand.
struct MirrorMicState: Equatable {
  let inUse: Bool
  let grant: String?
  let arm: String?
}

/// What a platform adapter may do for sound. `endPlayback` stops the local
/// output first and then sends Listen false under the same subscription on
/// the original live link.
enum MirrorSoundEffect: Equatable {
  case beginPlayback(grant: String, subscription: String)
  case endPlayback(grant: String, subscription: String)
}

/// What a platform adapter may do for the microphone. `sendOffer` is a type
/// 1 offer without a codec or samples; `beginCapture` opens the tap only
/// after the matching `inUse`; `sendEnd` is the best-effort type 3 End under
/// the old grant and arm.
enum MirrorMicEffect: Equatable {
  case requestPermission(arm: String)
  case sendOffer(grant: String, arm: String)
  case beginCapture(grant: String, arm: String)
  case endCapture(grant: String, arm: String)
  case sendEnd(grant: String, arm: String)
}

/// Both halves are always returned, and each list is empty when that half
/// has nothing to do. The lists never contain samples or wire bytes.
struct MirrorAudioEffects: Equatable {
  var sound: [MirrorSoundEffect]
  var mic: [MirrorMicEffect]

  init(sound: [MirrorSoundEffect] = [], mic: [MirrorMicEffect] = []) {
    self.sound = sound
    self.mic = mic
  }
}
