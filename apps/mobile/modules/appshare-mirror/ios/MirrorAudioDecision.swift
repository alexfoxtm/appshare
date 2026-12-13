import Foundation

private protocol MirrorObservedGrant: Equatable {
  var token: String { get }
  var display: String { get }
  var picture: MirrorPictureGrantTag { get }
  var isValid: Bool { get }
}

extension MirrorMicGrant: MirrorObservedGrant {}
extension MirrorSoundGrant: MirrorObservedGrant {}

/// Only a new Mac offer may replace a withdrawn grant. A full history disables new
/// decisions for the rest of this session instead of reviving an earlier offer.
private struct MirrorGrantHistory<Grant: MirrorObservedGrant>: Equatable {
  private(set) var current: Grant?
  private var retired = Set<String>()

  mutating func observe(_ grant: Grant?, owner: MirrorAudioOwner?) -> Grant? {
    guard let owner, owner.isBindable else {
      withdraw()
      return nil
    }
    if let previous = current,
      previous.picture != owner.picture || previous.display != owner.display {
      withdraw()
    }
    guard let grant, grant.isValid, grant.picture == owner.picture, grant.display == owner.display else {
      withdraw()
      return nil
    }
    if current == grant || retired.contains(grant.token) { return current }
    withdraw()
    guard retired.count < 1024, !retired.contains(grant.token) else { return nil }
    current = grant
    return grant
  }

  mutating func withdraw() {
    if let current { retired.insert(current.token) }
    current = nil
  }
}

/// The sound half of the viewer's media consent: explicit Listen only,
/// default off, bound to one owner, picture and grant.
///
/// The grant token is part of the binding: the Mac's next grant on an
/// unchanged picture is a different G and needs a fresh Listen. Every loss
/// returns the one effect that stops the old playback and its subscription.
struct MirrorSoundConsent: Equatable {
  enum Phase: Equatable {
    case off
    case listening(owner: MirrorAudioOwner, grant: MirrorSoundGrant, subscription: String)
  }

  private(set) var phase: Phase = .off
  private var subscriptions: Set<String> = []
  private var offers = MirrorGrantHistory<MirrorSoundGrant>()
  private var source: MirrorAudioOwner?

  mutating func observe(_ grant: MirrorSoundGrant?, owner: MirrorAudioOwner?) -> MirrorSoundGrant? {
    if source != owner { offers.withdraw() }
    source = owner
    return offers.observe(grant, owner: owner)
  }

  /// An explicit Listen press. It starts only under a live owner, the
  /// current grant for that picture and a fresh subscription.
  mutating func listen(
    owner: MirrorAudioOwner, foreground: Bool, grant: MirrorSoundGrant?, subscription: String
  ) -> [MirrorSoundEffect] {
    guard case .off = phase, foreground, owner.isBindable, let grant, grant.isValid,
      offers.current == grant,
      grant.picture == owner.picture, grant.display == owner.display,
      MirrorAudioIdentity.isNonzeroUUID(subscription),
      subscription != grant.token, subscription != owner.display, subscription != owner.picture.scope,
      subscriptions.count < 1024, subscriptions.insert(subscription).inserted
    else { return [] }
    phase = .listening(owner: owner, grant: grant, subscription: subscription)
    return [.beginPlayback(grant: grant.token, subscription: subscription)]
  }

  /// Reconcile with one fresh observation. A withdrawal, owner change,
  /// background or picture change stops the current playback; an unchanged
  /// grant keeps it.
  mutating func reconcile(
    owner: MirrorAudioOwner?, foreground: Bool, grant: MirrorSoundGrant?
  ) -> [MirrorSoundEffect] {
    guard case let .listening(current, currentGrant, _) = phase else { return [] }
    guard foreground, owner == current, let grant, grant == currentGrant,
      grant.picture == current.picture, grant.display == current.display
    else { return end() }
    return []
  }

  /// A visible Stop from a displayed control. Only the exact owner and the
  /// subscription it was shown for may end playback; a retained Stop never
  /// retires its replacement. The grant stays current, so a fresh Listen
  /// under it may still start.
  @discardableResult
  mutating func stop(owner: MirrorAudioOwner, subscription: String) -> [MirrorSoundEffect] {
    guard case let .listening(current, _, currentSubscription) = phase,
      owner == current, subscription == currentSubscription
    else { return [] }
    return end()
  }

  /// An audio interruption or route change ends playback and never resumes
  /// it automatically: the next start is a fresh Listen.
  mutating func interrupted() -> [MirrorSoundEffect] { end() }

  mutating func routeChanged() -> [MirrorSoundEffect] { end() }

  /// Unconditional cleanup for loss, interruption or route change: end
  /// whatever plays under its own grant and subscription.
  private mutating func end() -> [MirrorSoundEffect] {
    guard case let .listening(_, grant, subscription) = phase else { return [] }
    phase = .off
    return [.endPlayback(grant: grant.token, subscription: subscription)]
  }
}

/// The microphone half: a separate consent from sound, with its own grant,
/// arm and receiving app. It never opens capture from a cached state; only
/// the Mac's matching `inUse` after an offer does.
struct MirrorMicConsent: Equatable {
  /// One explicit press, captured whole. The revision rotates with the
  /// target or offer, so a delayed permission answer can never arm a
  /// replacement.
  struct Press: Equatable {
    let owner: MirrorAudioOwner
    let grant: MirrorMicGrant
    let arm: String
    let revision: String
  }

  enum Phase: Equatable {
    case off
    case awaitingPermission(Press)
    case armed(owner: MirrorAudioOwner, grant: MirrorMicGrant, arm: String, demand: Bool)
  }

  private(set) var phase: Phase = .off
  private var spentTokens: Set<String> = []
  private var offers = MirrorGrantHistory<MirrorMicGrant>()

  mutating func observe(_ grant: MirrorMicGrant?, owner: MirrorAudioOwner?) -> MirrorMicGrant? {
    // An OS question can temporarily remove focus before any offer went out.
    // A new tap still needs a new foreground observation of this exact picture and app.
    guard owner != nil else { return nil }
    return offers.observe(grant, owner: owner)
  }

  /// The Share Microphone tap: the only path that may ask for OS
  /// permission. Denied, restricted, unknown, busy, a missing codec or
  /// another device stays silent and arms nothing. The arm is burned at the
  /// prompt; the grant M only when an offer is actually sent.
  mutating func share(
    owner: MirrorAudioOwner, foreground: Bool, grant: MirrorMicGrant?,
    permission: MirrorMicPermission, availability: MirrorMicAvailability,
    arm: String, revision: String
  ) -> [MirrorMicEffect] {
    guard case .off = phase, foreground, owner.isBindable, availability == .available,
      permission != .denied, permission != .restricted, permission != .unknown,
      let grant, grant.isValid, grant.picture == owner.picture, grant.display == owner.display,
      MirrorAudioIdentity.isNonzeroUUID(arm), !revision.isEmpty, arm != grant.token,
      arm != owner.display, arm != owner.picture.scope, arm != grant.recipient.launchID,
      offers.current == grant,
      spentTokens.count <= 2046, !spentTokens.contains(arm), !spentTokens.contains(grant.token)
    else { return [] }
    spentTokens.insert(arm)
    if permission == .undetermined {
      phase = .awaitingPermission(
        Press(owner: owner, grant: grant, arm: arm, revision: revision))
      return [.requestPermission(arm: arm)]
    }
    spentTokens.insert(grant.token)
    phase = .armed(owner: owner, grant: grant, arm: arm, demand: false)
    return [.sendOffer(grant: grant.token, arm: arm)]
  }

  /// The answer to the one permission prompt. The matching press is consumed
  /// either way, and it arms only when permission, availability, owner,
  /// foreground, target, grant, press revision and the current observation
  /// all still hold; a retired focus or a replacement needs a fresh tap.
  mutating func permissionResolved(
    _ permission: MirrorMicPermission, owner: MirrorAudioOwner, foreground: Bool,
    grant: MirrorMicGrant?, availability: MirrorMicAvailability,
    arm: String, revision: String, live: Bool
  ) -> [MirrorMicEffect] {
    guard case let .awaitingPermission(press) = phase, press.arm == arm,
      permission != .undetermined else {
      return []
    }
    phase = .off
    guard live, permission == .granted, availability == .available, foreground,
      owner == press.owner, let grant, grant == press.grant,
      grant.picture == owner.picture, grant.display == owner.display,
      revision == press.revision,
      offers.current == grant,
      spentTokens.count < 2048, !spentTokens.contains(grant.token)
    else { return [] }
    spentTokens.insert(grant.token)
    phase = .armed(owner: owner, grant: grant, arm: press.arm, demand: false)
    return [.sendOffer(grant: grant.token, arm: press.arm)]
  }

  /// One scoped kind 16 state. Only the exact current grant and arm count;
  /// `inUse` opens capture, its loss ends the arm at once, and a repeated or
  /// foreign state changes nothing. While demanding, the Mac's empty tuple
  /// is demand loss and ends capture with an End immediately.
  mutating func microphoneState(
    _ state: MirrorMicState, owner: MirrorAudioOwner
  ) -> [MirrorMicEffect] {
    guard case let .armed(current, grant, arm, demand) = phase, owner == current else { return [] }
    if state.grant == grant.token, state.arm == arm {
      if state.inUse, !demand {
        phase = .armed(owner: current, grant: grant, arm: arm, demand: true)
        return [.beginCapture(grant: grant.token, arm: arm)]
      }
      if !state.inUse, demand { return end() }
      return []
    }
    if demand, !state.inUse, state.grant == nil, state.arm == nil { return end() }
    return []
  }

  /// A visible Stop from a displayed control. Only the exact owner and the
  /// current arm it was shown for may end the arm, and a pending permission
  /// question is cancelled only for its matching press.
  @discardableResult
  mutating func stop(owner: MirrorAudioOwner, arm: String) -> [MirrorMicEffect] {
    if case let .awaitingPermission(press) = phase {
      guard owner == press.owner, arm == press.arm else { return [] }
      phase = .off
      return []
    }
    guard case let .armed(current, _, currentArm, _) = phase, owner == current, arm == currentArm
    else { return [] }
    return end()
  }

  /// Reconcile with one fresh observation. A changed owner, grant,
  /// recipient or background retires an offer or capture; a pending press is
  /// dropped without any wire effect because nothing was sent yet.
  mutating func reconcile(
    owner: MirrorAudioOwner?, foreground: Bool, grant: MirrorMicGrant?
  ) -> [MirrorMicEffect] {
    switch phase {
    case .off:
      return []
    case let .awaitingPermission(press):
      guard foreground, owner == press.owner, grant == press.grant else {
        phase = .off
        return []
      }
      return []
    case let .armed(current, currentGrant, _, _):
      guard foreground, owner == current, grant == currentGrant else { return end() }
      return []
    }
  }

  /// Interruption and route change end capture and flush; a re-enable is a
  /// fresh tap.
  mutating func interrupted() -> [MirrorMicEffect] { end() }

  mutating func routeChanged() -> [MirrorMicEffect] { end() }

  /// The OS permission changed while waiting or armed: anything but granted
  /// ends the attempt. An undetermined change while the prompt is open is
  /// no-op: the answer to that prompt is still the one that decides it.
  mutating func permissionChanged(_ permission: MirrorMicPermission) -> [MirrorMicEffect] {
    if case .awaitingPermission = phase {
      guard permission != .granted, permission != .undetermined else { return [] }
      phase = .off
      return []
    }
    guard permission != .granted else { return [] }
    return end()
  }

  private mutating func end() -> [MirrorMicEffect] {
    guard case let .armed(_, grant, arm, demand) = phase else {
      phase = .off
      return []
    }
    phase = .off
    if demand {
      return [
        .endCapture(grant: grant.token, arm: arm), .sendEnd(grant: grant.token, arm: arm),
      ]
    }
    return [.sendEnd(grant: grant.token, arm: arm)]
  }
}

/// The whole viewer decision layer: two independent consents over one
/// owner. Sound never enables the microphone and the microphone never
/// enables sound; only shared environment losses (owner replacement,
/// interruption, route change) stop both.
struct MirrorAudioDecision: Equatable {
  /// One fresh host observation, kept even while both halves are off so a
  /// delayed tap can never act on an owner or grant the host no longer has.
  struct Observation: Equatable {
    let owner: MirrorAudioOwner
    let foreground: Bool
    let soundGrant: MirrorSoundGrant?
    let micGrant: MirrorMicGrant?
  }

  private(set) var sound = MirrorSoundConsent()
  private(set) var mic = MirrorMicConsent()
  private var observation: Observation?

  private func isCurrent(owner: MirrorAudioOwner, foreground: Bool) -> Bool {
    guard let observation, observation.owner == owner, observation.foreground,
      foreground
    else { return false }
    return true
  }

  mutating func listen(
    owner: MirrorAudioOwner, foreground: Bool, grant: MirrorSoundGrant?, subscription: String
  ) -> MirrorAudioEffects {
    guard isCurrent(owner: owner, foreground: foreground),
      observation?.soundGrant == grant
    else { return MirrorAudioEffects() }
    return MirrorAudioEffects(
      sound: sound.listen(
        owner: owner, foreground: foreground, grant: grant, subscription: subscription))
  }

  mutating func stopSound(owner: MirrorAudioOwner, subscription: String) -> MirrorAudioEffects {
    MirrorAudioEffects(sound: sound.stop(owner: owner, subscription: subscription))
  }

  mutating func shareMicrophone(
    owner: MirrorAudioOwner, foreground: Bool, grant: MirrorMicGrant?,
    permission: MirrorMicPermission, availability: MirrorMicAvailability,
    arm: String, revision: String
  ) -> MirrorAudioEffects {
    guard isCurrent(owner: owner, foreground: foreground),
      observation?.micGrant == grant
    else { return MirrorAudioEffects() }
    return MirrorAudioEffects(
      mic: mic.share(
        owner: owner, foreground: foreground, grant: grant, permission: permission,
        availability: availability, arm: arm, revision: revision))
  }

  mutating func microphonePermissionResolved(
    _ permission: MirrorMicPermission, owner: MirrorAudioOwner, foreground: Bool,
    grant: MirrorMicGrant?, availability: MirrorMicAvailability, arm: String, revision: String
  ) -> MirrorAudioEffects {
    let live = isCurrent(owner: owner, foreground: foreground)
      && observation?.micGrant == grant
    return MirrorAudioEffects(
      mic: mic.permissionResolved(
        permission, owner: owner, foreground: foreground, grant: grant,
        availability: availability, arm: arm, revision: revision, live: live))
  }

  mutating func microphoneState(
    _ state: MirrorMicState, owner: MirrorAudioOwner
  ) -> MirrorAudioEffects {
    MirrorAudioEffects(mic: mic.microphoneState(state, owner: owner))
  }

  mutating func stopMicrophone(owner: MirrorAudioOwner, arm: String) -> MirrorAudioEffects {
    MirrorAudioEffects(mic: mic.stop(owner: owner, arm: arm))
  }

  mutating func microphonePermissionChanged(
    _ permission: MirrorMicPermission
  ) -> MirrorAudioEffects {
    MirrorAudioEffects(mic: mic.permissionChanged(permission))
  }

  /// Record one fresh host observation and reconcile both halves with it.
  /// The observation is retained even while both halves are off; a nil
  /// owner, interruption or route change invalidates it.
  mutating func reconcile(
    owner: MirrorAudioOwner?, foreground: Bool, soundGrant: MirrorSoundGrant?,
    micGrant: MirrorMicGrant?
  ) -> MirrorAudioEffects {
    let currentSound = sound.observe(soundGrant, owner: owner)
    let currentMic = mic.observe(micGrant, owner: owner)
    let soundEffects = sound.reconcile(
      owner: owner, foreground: foreground, grant: currentSound)
    let micEffects = mic.reconcile(owner: owner, foreground: foreground, grant: currentMic)
    if let owner, owner.isBindable, foreground {
      observation = Observation(
        owner: owner, foreground: foreground, soundGrant: currentSound, micGrant: currentMic)
    } else {
      observation = nil
    }
    return MirrorAudioEffects(sound: soundEffects, mic: micEffects)
  }

  mutating func interrupted() -> MirrorAudioEffects {
    observation = nil
    let soundEffects = sound.interrupted()
    let micEffects = mic.interrupted()
    return MirrorAudioEffects(sound: soundEffects, mic: micEffects)
  }

  mutating func routeChanged() -> MirrorAudioEffects {
    observation = nil
    let soundEffects = sound.routeChanged()
    let micEffects = mic.routeChanged()
    return MirrorAudioEffects(sound: soundEffects, mic: micEffects)
  }
}
