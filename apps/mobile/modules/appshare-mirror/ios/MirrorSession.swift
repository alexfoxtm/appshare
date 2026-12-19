import Foundation
import ImageIO
import os

/// The Mac's current pointer, ready to draw: its image and where its tip sits
/// in that image, in Mac points (the image is drawn 1:1, as on the Mac).
struct MirrorCursorSprite {
  let image: CGImage
  let hotspot: CGPoint
  let size: CGSize
}

@MainActor
final class MirrorSession {
  enum Connection: Equatable {
    case idle
    case connecting(macId: String)
    case connected(macId: String, macName: String)
    case reconnecting(macId: String, attempt: Int)
    case closed(macId: String, reason: String, message: String?)
  }

  enum Share: Equatable {
    case none
    case starting(target: String)
    case sharingScreen(displayId: String?, picture: MirrorGeometry.Size)
    case sharingWindow(app: String, title: String, picture: MirrorGeometry.Size)
    case ended(reason: String, endedOwner: String)
  }

  /// The exact choices a pending v2 window request published, as JavaScript
  /// receives them through `sources.window.offer`.
  struct WindowOffer: Equatable {
    struct Choice: Equatable {
      let id: String
      let app: String
      let title: String
    }

    let offerId: String
    let choices: [Choice]
  }

  struct Sources: Equatable {
    var screenOffered = false
    var displayId: String?
    var displays: [MirrorMirrorGrant.Display] = []
    var onlyDisplay: Bool?
    var mirrorAudio: MirrorAudio.Snapshot?
    var canControl = false
    var inputPaused = false
    var devicePicker = false
    /// The dedicated window request's published choices, exactly while the
    /// Mac's pending offer carries them.
    var windowOffer: WindowOffer? = nil
    /// The JS-facing control state: available, pending or active. Absent
    /// when this connection has no approved control path.
    var controlState: String?
    /// One visible offer and exactly one ask/decision cycle. Stable across
    /// duplicates of that offer and through active; a new random UUID after
    /// denial, withdrawal, timeout, a new offer or any presentation change.
    var controlRevision: String? = nil
    /// Why a live picture has no control offer: "taken" or "stopped".
    var controlHold: String? = nil
    /// True only while control is active and the live current keyboard
    /// responder belongs to this presentation. Independent of IME height.
    var controlKeyboard = false
    /// The Mac's Spaces offer for the shown display, only while this device
    /// holds a whole-display control grant. Absent is never an empty offer.
    var spaces: MirrorSpacesOffer? = nil
    /// Native capability: a valid offer, an ownership identity and a live
    /// whole-display lease. JS shows the row only for true.
    var canSelectSpaces = false
    /// Opaque identity of one attachment (session, display, grant). JS only
    /// carries it; it is never the grant.
    var spacesOwnership: String? = nil
    /// The desktop our running switch is leaving for, once the Mac showed it.
    /// The row marks it and takes no taps until the new desktop is drawn.
    var switchingSpace: String? = nil
    /// The Mac's advertised CFBundleShortVersionString from its window list.
    /// Nil when the host sends none, so the diagnosis stays generic.
    var hostVersion: String? = nil
    var deniedPermission: String? = nil
    /// The Mac's own lock state from its window list: its screen is locked
    /// ("macLocked") or another user is on its console ("otherUserOnScreen").
    /// Nil when the list says neither. Never a guess from a missing list.
    var unavailable: String? = nil
    /// Why a shared window's picture stopped moving: the Mac's own
    /// word ("minimized", "otherSpace", "appHidden"), nil while it moves.
    /// Absent from a Mac that never sends the wait, so the picture behaves
    /// as before.
    var windowWait: MirrorSharedWindowWait.Reason? = nil
  }

  var connection: Connection = .idle {
    didSet { if connection != oldValue { onConnection?(connection) } }
  }
  var share: Share = .none {
    didSet { if share != oldValue { onShare?(share) } }
  }
  var sources = Sources() {
    didSet { if sources != oldValue { onSources?(sources) } }
  }

  var onConnection: ((Connection) -> Void)?
  var onShare: ((Share) -> Void)?
  var onSources: ((Sources) -> Void)?
  /// The slow-link verdict changed. Fed by the live link's own ping round
  /// trips; only a change is published, never a periodic repeat.
  var onSlowLink: ((Bool) -> Void)?
  var onHostSettings: ((MirrorHostSettings) -> Void)?
  var onFirstFrame: ((Int, MirrorGeometry.Size, AppShareMirrorView.ShareTarget) -> Void)?
  var onPictureSizeChanged: ((Int, MirrorGeometry.Size) -> Void)?
  var onShareEnded: (() -> Void)?
  /// The armed control state changed (grant, revoke, pause or frame acknowledged).
  var onControlChanged: (() -> Void)?
  /// The mounted view's registration. A lease is bound to the registration
  /// that admitted it, so detach or re-attach retires it without waiting for
  /// any asynchronous cleanup. Setting it never retires control by itself:
  /// the departing view says which registration it is leaving.
  var viewCallbackOwner: UUID?
  weak var liveViewHost: AppShareMirrorView?

  /// One accepted window icon crossed to JavaScript; never a file, never logged.
  var onWindowArtwork: ((MirrorWindowArtwork) -> Void)?
  /// The Mac's text focus changed. The payload carries only
  /// editability and the caret's frame, never field text or content.
  var onTextInputFocus: ((MirrorTextInputFocus) -> Void)?
  var onCapturePointerRelease: (() -> Data?)?
  /// The Mac's pointer shape changed (kind 14), was cleared, or a link
  /// retired. The view redraws its pointer from `cursorSprite`.
  var onCursorShapeChanged: (() -> Void)?
  /// The Mac's current pointer image and tip; nil before one arrives and
  /// after the link retires.
  private(set) var cursorSprite: MirrorCursorSprite?
  /// Whether that image is one of macOS's standard cursors (kind 50). An
  /// absent flag is standard, as on the Mac.
  private(set) var cursorIsStandard = true
  /// Kind 50's flag, held for the kind 14 that follows it.
  private var pendingCursorStandard: Bool?
  private static let cursorLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.appshare.ipad", category: "MirrorCursor")
  private(set) var lastFrame: (id: Int, size: MirrorGeometry.Size, target: AppShareMirrorView.ShareTarget)?
  var transport: MirrorTransport?
  let decoder: MirrorFrameDecoder
  private var slowLink = MirrorSlowLink()
  private var slowLinkValue = false

  /// The last published slow-link verdict; the module's getter serves a late screen.
  var isSlowLink: Bool { slowLinkValue }

  typealias PictureGrant = MirrorPictureGrantTag

  private struct PendingShare {
    let id: UUID
    let generation: Int
    let request: MirrorViewerModeRequest
    let deadline: ContinuousClock.Instant
    let continuation: CheckedContinuation<Void, Error>
    let timeout: Task<Void, Never>
    let focus: MirrorRouteFocus?
    let isAppActive: @MainActor () -> Bool
    var sent = false
    var lastSentPreferences: MirrorStreamPreferences?
    var grant: PictureGrant?
    /// v2: the choices the Mac published once for this request, the pending
    /// generation that carried them, and the one opaque id this device chose.
    var windowChoices: [MirrorViewerModeState.SingleWindow.Choice]?
    var choicesGeneration: String?
    var chosenId: String?
    var choiceSent = false
  }

  private struct PendingRegrant {
    let id: UUID
    let request: MirrorViewerModeRequest
    let picture: PictureGrant
    let deadline: ContinuousClock.Instant
    let continuation: CheckedContinuation<Void, Error>
    let timeout: Task<Void, Never>
    let focus: MirrorRouteFocus?
    var sent = false
  }

  private enum StartOutcome: String {
    case emptyOffer, offerTimeout, screenLocked
  }

  private struct HomeRouteFailure {
    let epoch: Int
    let admission: MirrorModuleLifecycle.Admission
    let macId: String
    let attempt: String
    let code: String
  }

  private struct ConnectionOwner {
    var epoch = 0
    var admission: MirrorModuleLifecycle.Admission?
    var routeAttempt: String?
    var homeFailure: HomeRouteFailure?
    var selection: MirrorHomeSelection?
    var startOutcome: HomeRouteFailure?
  }

  private let connectionOwner = OSAllocatedUnfairLock(initialState: ConnectionOwner())
  private var connectEpoch: Int { connectionOwner.withLock { $0.epoch } }
  /// The owner epoch a bounded picture loss captures. Every grant of this
  /// connection carries the same value, so an expiry can never end a
  /// replacement that advanced the epoch.
  var ownerEpoch: Int { connectEpoch }
  private let viewOnly: Bool
  let singleWindowVersion: Int
  private var routeSequence: UInt64 = 0
  private var routeGate: (attempt: String, token: HomeRouteGate.Token)?
  private var pendingRoute:
    (
      token: String, macId: String, admission: MirrorModuleLifecycle.Admission?,
      selection: MirrorHomeSelection?, gate: HomeRouteGate.Token?
    )?
  private var unwatchPending: (@Sendable () -> Void)?
  private var unwatchLive: (@Sendable () -> Void)?
  private var closing = false
  private var pendingStartOutcome: HomeRouteFailure?
  private var link: (any MirrorLink)?
  private var transportTurn: Task<Result<[String: String], MirrorModuleError>, Never>?
  private var wireTurn: Task<Void, Never>?
  // Reconnect owner: one retry window per drop until a stable link resets it.
  private var retryAttempt = 0
  private var retryBudget = 0
  private var retryClose: Task<Void, Never>?
  private var retryCancel: (() -> Void)?
  private var stableCancel: (() -> Void)?
  /// When the live link opened; a drop is stable only after the policy's window.
  private var linkOpenedAt: ContinuousClock.Instant?
  /// The retry's target, kept so a path change or a return to the app can re-arm it.
  private var retryMacId: String?
  private var retryMacName: String?
  /// This wait already fired a fast retry; one per armed wait.
  private var retryFastFired = false
  /// A retry timer is armed and has not fired yet.
  private var retryWaiting = false
  /// The last fast retry on `now`; the floor is measured from it.
  private var lastFastRetryAt: ContinuousClock.Instant?
  private var stopRequested = false
  /// This retry window was started by a transport loss, so the route must still admit it.
  private var retryNeedsRoute = false
  /// The Mac's own goodbye reason for this retry window, so its final close can still say why.
  private var retryHostReason: String?
  var reconnect = MirrorReconnectPolicy()
  /// Fences late callbacks from an attempt retired inside the same retry window.
  private var openGeneration = 0
  /// Deterministic test seam for the backoff and stable timers.
  private let retrySchedule: (Duration, @escaping @MainActor () -> Void) -> (() -> Void)
  private var shareGeneration = 0
  private var frameId = 0
  private var pendingShare: PendingShare?
  private var pendingRegrant: PendingRegrant?
  private var runningPicture: PictureGrant?
  /// The one kind-44 floor shared by the decoder's recovery asks and the
  /// view's lift ask, and the one deferred recovery flush it can arm.
  private let keyframeThrottle = MirrorKeyframeThrottle<PictureGrant>()
  private var keyframeFlush: DispatchWorkItem?
  private var keyframeFlushAt: UInt64?
  private var windowFocus: MirrorRouteFocus?
  /// The Mac's last word on why the shared window's picture waits.
  /// Kept beside the published sources so every rebuild carries it, and
  /// cleared when the picture moves, the wait ends or the link closes.
  private var windowWait: MirrorSharedWindowWait.Reason?
  private var pictureSequence: UInt64?
  /// The registration whose surface last accepted a frame. Session-wide
  /// sequence numbers survive a rehost; this does not, so a freshly attached
  /// view must see its own frame before control can be offered.
  private var picturePresentation: UUID?
  private var windowList: MirrorWindowList?
  /// The app icons of the one live choices list. Cleared on choose, close,
  /// lock, background, a new list or leaving; kept in memory only.
  private var artwork = MirrorWindowArtworkStore()
  private let offerNow: () -> ContinuousClock.Instant
  /// The session clock for the fast-retry floor; injectable for the probe.
  private let now: () -> ContinuousClock.Instant
  private var offerWait: (deadline: ContinuousClock.Instant, timeout: Task<Void, Never>)?
  private var reservedGeneration: String?
  private var pane: (size: MirrorGeometry.Size, localCursor: Bool)?
  /// The resting picture slot JS laid out, tied to the connection it came
  /// from. It sizes a fresh Match display only; the pane sizes input.
  private var matchRequestSize: (size: MirrorGeometry.Size, owner: Int)?
  private var displayFPS = 60
  private(set) var streamPreferences: MirrorStreamPreferences?
  private var committedViewport: MirrorViewportMessage?
  private var updatePictureBinding: (@MainActor (PictureGrant?) -> Bool)?

  // MARK: - Host settings (kind 16/17: quality)

  /// One change's outcome: what was asked, whether the Mac took it, and the
  /// state it answered with.
  struct MirrorQualityAnswer {
    let field: MirrorQualityField
    /// The exact value asked (for Auto, the value it restores), or nil when
    /// the selection sent nothing.
    let requested: Double?
    let applied: Bool
    let settings: MirrorHostSettings
  }

  /// The Mac's settings for this connection as kind 16 last reported them;
  /// nil before the first one (an older Mac, or not connected yet). The one
  /// quality state: the UI reads it, never a copy of its own.
  private(set) var hostSettings: MirrorHostSettings?

  /// This device's last acknowledged change per field: the value it set, the
  /// value right before it (what Auto restores), and the Home/away domain it
  /// set it in. Only a real, answered change records one; a host update that
  /// moves that field or the domain retires it, so Auto never reverts a choice
  /// this device did not make.
  private struct QualityPin: Equatable {
    let value: Double
    let restore: Double?
    let away: Bool
  }
  private var qualityPins: [MirrorQualityField: QualityPin] = [:]

  /// The bitrate this device last set and the Mac confirmed; nil while Auto.
  var qualityPinnedBitrate: Int? { qualityPins[.bitrate].flatMap { Int(exactly: $0.value) } }
  /// The frame rate limit this device last set and the Mac confirmed; nil while Auto.
  var qualityPinnedMaxFPS: Int? { qualityPins[.maxFPS].flatMap { Int(exactly: $0.value) } }
  /// The capture scale this device last set and the Mac confirmed; nil while Auto.
  var qualityPinnedCaptureScale: Double? { qualityPins[.captureScale]?.value }
  /// The bitrate of the change waiting for its readback; nil when none waits.
  var qualityPendingBitrate: Int? {
    settingsWaiter.flatMap { $0.field == .bitrate ? Int(exactly: $0.target) : nil }
  }
  /// The frame rate limit of the change waiting for its readback; nil when none waits.
  var qualityPendingMaxFPS: Int? {
    settingsWaiter.flatMap { $0.field == .maxFPS ? Int(exactly: $0.target) : nil }
  }
  /// The capture scale of the change waiting for its readback; nil when none waits.
  var qualityPendingCaptureScale: Double? {
    settingsWaiter.flatMap { $0.field == .captureScale ? $0.target : nil }
  }

  /// One change in flight: the token the Mac echoes, what it asks, and the
  /// caller's continuation, resumed exactly once.
  private final class SettingsWaiter {
    let token: Int
    let field: MirrorQualityField
    let target: Double
    let automatic: Bool
    /// The field's value just before the change; nil once a host update makes
    /// it unreliable.
    var restore: Double?
    /// The domain the change was sent in; a different answer domain
    /// invalidates `restore`.
    let away: Bool
    let timeout: Task<Void, Never>
    private var continuation: CheckedContinuation<MirrorQualityAnswer, Error>?

    init(
      token: Int, field: MirrorQualityField, target: Double, automatic: Bool, restore: Double?,
      away: Bool, timeout: Task<Void, Never>,
      continuation: CheckedContinuation<MirrorQualityAnswer, Error>
    ) {
      self.token = token
      self.field = field
      self.target = target
      self.automatic = automatic
      self.restore = restore
      self.away = away
      self.timeout = timeout
      self.continuation = continuation
    }

    /// Resumes the caller once; later answers, timeouts or closes are no-ops.
    func finish(_ result: Result<MirrorQualityAnswer, Error>) {
      guard let continuation else { return }
      self.continuation = nil
      continuation.resume(with: result)
    }
  }
  private var settingsWaiter: SettingsWaiter?
  /// Strictly increasing for this process, never reset (the Mac's token rule).
  private var settingsToken = 0
  /// How long one change waits for its kind 16 answer, as on Android.
  static let settingsDeadline: Duration = .seconds(15)

  init(
    decoder: MirrorFrameDecoder = UnavailableFrameDecoder(), viewOnly: Bool = false,
    singleWindowVersion: Int = 2,
    offerNow: @escaping () -> ContinuousClock.Instant = { .now },
    now: @escaping () -> ContinuousClock.Instant = { .now },
    retrySchedule: @escaping (Duration, @escaping @MainActor () -> Void) -> (() -> Void) = { delay, fire in
      let task = Task { @MainActor in
        try? await Task.sleep(for: delay)
        if !Task.isCancelled { fire() }
      }
      return { task.cancel() }
    }
  ) {
    self.decoder = decoder
    self.viewOnly = viewOnly
    self.singleWindowVersion = singleWindowVersion
    self.offerNow = offerNow
    self.now = now
    self.retrySchedule = retrySchedule
  }

  nonisolated func isCurrent(owner: Int) -> Bool {
    // Network callbacks and the writer can run on different threads.
    // Never enter admission or selection while holding connectionOwner.
    let current = connectionOwner.withLock { $0 }
    guard current.epoch == owner, current.admission?.failure == nil,
      current.selection?.current() != false else { return false }
    return connectionOwner.withLock { $0.epoch == owner }
  }

  /// The owner half of `isCurrent` for a write commit that already holds the
  /// admission lock through `Admission.whileActive`. It must never read
  /// `Admission.failure`: that lock is nonrecursive and already held.
  nonisolated func ownerIsCurrent(_ owner: Int) -> Bool {
    let current = connectionOwner.withLock { $0 }
    return current.epoch == owner && current.selection?.current() != false
  }

  // The module pins the active admission for this read. Never wait on a dial or writer.
  nonisolated func currentHomeRouteFailure(
    macId: String, attempt: String, admission: MirrorModuleLifecycle.Admission
  ) -> String? {
    connectionOwner.withLockIfAvailable { owner -> String? in
      guard let failure = owner.homeFailure, failure.epoch == owner.epoch,
        failure.admission === admission, failure.attempt.utf8.elementsEqual(attempt.utf8),
        failure.macId.utf8.elementsEqual(macId.utf8)
      else { return nil }
      return failure.code
    } ?? nil
  }

  nonisolated func currentMirrorStartOutcome(
    macId: String, attempt: String, admission: MirrorModuleLifecycle.Admission
  ) -> String? {
    connectionOwner.withLockIfAvailable { owner -> String? in
      guard let result = owner.startOutcome, result.epoch == owner.epoch,
        result.admission === admission, result.attempt.utf8.elementsEqual(attempt.utf8),
        result.macId.utf8.elementsEqual(macId.utf8)
      else { return nil }
      return result.code
    } ?? nil
  }

  var ownerToken: String? {
    guard hasLiveOwner else { return nil }
    let owner = connectionOwner.withLock { $0 }
    guard owner.admission?.failure == nil, owner.selection?.current() != false else { return nil }
    return owner.routeAttempt ?? "legacy-\(owner.epoch)"
  }

  private var hasLiveOwner: Bool {
    guard !closing else { return false }
    switch connection {
    case .connecting, .connected, .reconnecting: return true
    case .idle, .closed: return false
    }
  }

  private func releasePendingGate() {
    guard let gate = pendingRoute?.gate else { return }
    HomeRouteGate.shared.release(gate)
  }

  /// Releases the exact route token; a stale attempt never clears a newer one.
  private func releaseRouteGate(_ attempt: String?) {
    guard let held = routeGate, attempt == nil || held.attempt == attempt else { return }
    routeGate = nil
    HomeRouteGate.shared.release(held.token)
  }

  /// Hello's last owner check and handoff in one admission step. UIKit state
  /// is not involved; the epoch is MainActor state, so the snapshot suffices.
  private func helloCommit(owner: Int) -> MirrorWriteCommit {
    { [weak self] write in
      guard let self else { return false }
      let current = self.connectionOwner.withLock { $0 }
      guard current.epoch == owner, current.selection?.current() != false else { return false }
      func commit() -> Bool {
        guard current.selection?.current() != false else { return false }
        write()
        return true
      }
      if let admission = current.admission { return admission.whileActive(commit) }
      return commit()
    }
  }

  @discardableResult
  private func advanceEpoch(
    admission: MirrorModuleLifecycle.Admission? = nil, routeAttempt: String? = nil
  ) -> Int {
    pendingStartOutcome = nil
    inputFence.reset()
    lastPointerPoint = nil
    return connectionOwner.withLock { owner in
      owner.startOutcome = nil
      owner.homeFailure = nil
      owner.epoch += 1
      owner.admission = admission
      owner.routeAttempt = routeAttempt
      owner.selection = nil
      return owner.epoch
    }
  }

  func retireEndedAdmission() {
    let owner = connectionOwner.withLock { $0 }
    if pendingStartOutcome?.admission.failure != nil { pendingStartOutcome = nil }
    if owner.startOutcome?.admission.failure != nil {
      connectionOwner.withLock { $0.startOutcome = nil }
    }
    if let failed = owner.homeFailure, failed.admission.failure != nil {
      connectionOwner.withLock { $0.homeFailure = nil }
    }
    if let pending = pendingRoute, pending.admission?.failure != nil {
      releasePendingGate()
      pendingRoute = nil
      unwatchPending?()
      unwatchPending = nil
    }
    guard let failure = owner.admission?.failure else { return }
    closeConnection(expectedEpoch: owner.epoch, reason: failure.connectionReason, message: failure.message, error: failure)
  }

  // One owner for this session's lifetime, including all connection epochs.
  func installPictureBinding(_ update: @escaping @MainActor (PictureGrant?) -> Bool) -> Bool {
    guard updatePictureBinding == nil, connectEpoch == 0 else { return false }
    updatePictureBinding = update
    return true
  }

  func connect(macId: String, macName: String, admission: MirrorModuleLifecycle.Admission? = nil)
    async throws -> [String: String]
  {
    guard pendingRoute?.selection == nil, connectionOwner.withLock({ $0.selection == nil }) else {
      throw MirrorModuleError.homeRouteUnavailable
    }
    let turn = try beginConnect(macId: macId, macName: macName, admission: admission, routeAttempt: nil)
    return try await turn.value.get()
  }

  func prepareRoute(macId: String, selection: MirrorHomeSelection? = nil, admission: MirrorModuleLifecycle.Admission? = nil) throws -> String {
    if let failure = admission?.failure { throw failure }
    guard routeSequence < UInt64.max else { throw MirrorModuleError.cancelled }
    routeSequence += 1
    let token = "route-\(routeSequence)"
    // Only this reservation can be admitted. Replacing or releasing it invalidates
    // the old token permanently, even if its bridge call has yet to run.
    unwatchPending?()
    releasePendingGate()
    pendingRoute = nil
    unwatchPending = nil
    var gate: HomeRouteGate.Token?
    if let selection {
      guard selection.current(), let remove = selection.observe({ [weak self] in
        Task { @MainActor in await self?.releaseRoute(token) }
      }) else { throw MirrorModuleError.homeRouteUnavailable }
      unwatchPending = remove
      // One Home route at a time: a live Terminal admission refuses this.
      guard let acquired = HomeRouteGate.shared.acquireMirror() else {
        unwatchPending?()
        unwatchPending = nil
        throw MirrorModuleError.homeRouteUnavailable
      }
      gate = acquired
    }
    pendingRoute = (token, macId, admission, selection, gate)
    return token
  }

  func connectRoute(
    macId: String, attempt: String, macName: String? = nil,
    admission: MirrorModuleLifecycle.Admission? = nil
  ) async throws -> [String: String] {
    guard let pendingRoute, pendingRoute.token == attempt,
      pendingRoute.macId == macId, pendingRoute.admission === admission
    else { throw MirrorModuleError.cancelled }
    self.pendingRoute = nil
    unwatchPending?()
    unwatchPending = nil
    guard pendingRoute.selection?.current() != false else {
      if let gate = pendingRoute.gate { HomeRouteGate.shared.release(gate) }
      throw MirrorModuleError.homeRouteUnavailable
    }
    retireEndedAdmission()
    guard !hasLiveOwner else {
      if let gate = pendingRoute.gate { HomeRouteGate.shared.release(gate) }
      throw MirrorModuleError.superseded
    }
    routeGate = pendingRoute.gate.map { (attempt: attempt, token: $0) }
    let label = macName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    do {
      let turn = try beginConnect(
        macId: macId, macName: label.isEmpty ? macId : label, admission: admission,
        routeAttempt: attempt, selection: pendingRoute.selection)
      return try await turn.value.get()
    } catch {
      releaseRouteGate(attempt)
      throw error
    }
  }

  func releaseRoute(_ attempt: String) async {
    if pendingRoute?.token == attempt {
      releasePendingGate()
      pendingRoute = nil
      unwatchPending?()
      unwatchPending = nil
    }
    if pendingStartOutcome?.attempt == attempt { pendingStartOutcome = nil }
    let live = connectionOwner.withLock { owner in
      if owner.startOutcome?.attempt == attempt { owner.startOutcome = nil }
      if owner.homeFailure?.attempt == attempt { owner.homeFailure = nil }
      return owner.routeAttempt == attempt
    }
    releaseRouteGate(attempt)
    guard live else { return }
    await closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")?.value
  }

  func disconnectRoute(_ token: String) async {
    guard ownerToken == token else { return }
    await closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")?.value
  }

  func stopSharingRoute(_ token: String) async {
    guard ownerToken == token else { return }
    // A Stop during a retry window still owns the same route: without it a
    // userDisconnected Stop would silently no-op while the retry redials.
    if case .reconnecting = connection { } else if pendingShare == nil && runningPicture == nil { return }
    await closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")?.value
  }

  private func beginConnect(
    macId: String, macName: String, admission: MirrorModuleLifecycle.Admission?, routeAttempt: String?,
    selection: MirrorHomeSelection? = nil, retrying: Bool = false
  ) throws -> Task<Result<[String: String], MirrorModuleError>, Never> {
    guard let transport else { throw MirrorModuleError.notConnected }
    if let failure = admission?.failure { throw failure }
    let owner: Int
    if retrying {
      // The retry window already advanced the epoch and retired the old link.
      owner = connectEpoch
      closing = false
    } else {
      owner = advanceEpoch(admission: admission, routeAttempt: routeAttempt)
      closing = false
      stopRequested = false
      cancelRetry()
      retryAttempt = 0
      retryBudget = 0
      _ = retireConnection(error: .cancelled)
    }
    if let selection {
      connectionOwner.withLock { $0.selection = selection }
      guard let remove = selection.observe({ [weak self] in
        Task { @MainActor in await self?.disconnect(expectedEpoch: owner) }
      }) else { throw MirrorModuleError.homeRouteUnavailable }
      unwatchLive = remove
    }
    if !retrying {
      let opening = Connection.connecting(macId: macId)
      if connection == opening { onConnection?(opening) }
      else { connection = opening }
    }
    let previous = transportTurn
    let turn = Task { @MainActor in
      _ = await previous?.value
      return await self.open(
        transport, owner: owner, admission: admission, macId: macId, macName: macName, retrying: retrying)
    }
    transportTurn = turn
    return turn
  }

  private func open(
    _ transport: any MirrorTransport, owner: Int, admission: MirrorModuleLifecycle.Admission?, macId: String, macName: String,
    retrying: Bool = false
  ) async -> Result<[String: String], MirrorModuleError> {
    guard connectEpoch == owner else { return .failure(admission?.failure ?? .superseded) }
    openGeneration += 1
    let generation = openGeneration
    do {
      if let failure = admission?.failure { throw failure }
      let onMessage: @MainActor (MirrorInbound) -> Void = { [weak self] inbound in
        guard let self, inbound.owner == owner, admission?.failure == nil,
          self.openGeneration == generation
        else { return }
        self.receive(inbound)
      }
      let onClose: @MainActor (MirrorGoodbye) -> Void = { [weak self] goodbye in
        guard let self, self.openGeneration == generation, self.connectEpoch == owner else { return }
        if let failure = admission?.failure {
          self.closeConnection(
            expectedEpoch: owner, reason: failure.connectionReason, message: failure.message, error: failure)
        } else if goodbye.windowClosed, !self.stopRequested, self.ownerToken != nil,
          (self.pendingShare?.grant ?? self.runningPicture)?.windowId != nil {
          self.closeConnection(expectedEpoch: owner, reason: "windowClosed")
        } else if !goodbye.windowClosed && self.shouldRetry(goodbye) {
          self.closeForRetry(
            expectedEpoch: owner, macId: macId, macName: macName, routeRequired: goodbye.transportLost,
            hostReason: goodbye.closeReason)
        } else if let reason = goodbye.closeReason {
          self.closeConnection(expectedEpoch: owner, reason: reason, message: goodbye.message)
        } else {
          self.closeConnection(expectedEpoch: owner, reason: "networkLost", message: goodbye.message)
        }
      }
      let selection = connectionOwner.withLock { $0.selection }
      let opened: any MirrorLink
      if let live = transport as? MirrorLiveTransport {
        // The last owner check and the Hello handoff share the exact admission,
        // so a synchronous retirement cannot return between them.
        opened = try await live.open(
          macId: macId, selection: selection, owner: owner,
          helloCommit: self.helloCommit(owner: owner), onMessage: onMessage, onClose: onClose)
      } else {
        opened = try await transport.open(
          macId: macId, selection: selection, owner: owner,
          onMessage: onMessage, onClose: onClose)
      }
      guard isCurrent(owner: owner) else {
        await opened.close()
        throw admission?.failure ?? MirrorModuleError.superseded
      }
      link = opened
      (opened as? MirrorRoundTripLink)?.onRoundTrip = { [weak self] at, rtt in
        guard let self, self.link === opened else { return }
        self.judgeSlowLink(at: at, rttMillis: rtt)
      }
      // A list can arrive before open returns. Only a successful open starts the wait.
      if viewOnly, windowList == nil {
        let deadline = offerNow() + .seconds(3)
        let timeout = Task { @MainActor [weak self] in
          do { try await ContinuousClock().sleep(until: deadline) } catch { return }
          self?.expireOfferWait(owner: owner)
        }
        offerWait = (deadline, timeout)
      }
      connection = .connected(macId: macId, macName: macName)
      linkOpenedAt = now()
      if retrying {
        armStable()
        retryHostReason = nil
      }
      // A selected Home route withholds its pre-open catalog, so admission is
      // the one publication: screen and window eligibility decided together.
      if isSelectedHomeRoute {
        if windowList != nil { publishSources() }
      } else if windowList?.viewerModes?.singleWindow != nil {
        publishSources()
      }
      return .success(["macId": macId, "macName": macName])
    } catch {
      guard connectEpoch == owner else { return .failure(admission?.failure ?? .superseded) }
      let failure = admission?.failure ?? MirrorModuleError.connectFailure(error)
      if retrying {
        // The retry owner decides: no epoch advance, no terminal publication here.
        _ = retireConnection(error: failure)
        return .failure(failure)
      }
      let attempt = connectionOwner.withLock { $0.routeAttempt }
      releaseRouteGate(attempt)
      let retirement = advanceEpoch()
      _ = retireConnection(error: failure)
      switch failure {
      case .homeIdentityUnavailable, .homePinMismatch, .homeRouteAmbiguous:
        // Bound the synchronous comparison even for an oversized saved identifier.
        if let attempt, let admission, admission.failure == nil, macId.utf8.count <= 1024 {
          connectionOwner.withLock { state in
            guard state.epoch == retirement else { return }
            state.homeFailure = HomeRouteFailure(
              epoch: retirement, admission: admission, macId: macId, attempt: attempt, code: failure.code)
          }
        }
      case .homeRouteUnavailable, .homeProtocolMismatch:
        if viewOnly, let attempt, let admission, admission.failure == nil, macId.utf8.count <= 1024 {
          connectionOwner.withLock { state in
            guard state.epoch == retirement else { return }
            state.startOutcome = HomeRouteFailure(
              epoch: retirement, admission: admission, macId: macId, attempt: attempt,
              code: failure.code)
          }
        }
      default: break
      }
      connection = .closed(macId: macId, reason: failure.connectionReason, message: failure.message)
      return .failure(failure)
    }
  }

  func disconnect(expectedEpoch: Int? = nil) async {
    guard windowFocus == nil || expectedEpoch != nil else { return }
    await closeConnection(expectedEpoch: expectedEpoch, reason: "userDisconnected")?.value
  }

  func stopSharing(expectedEpoch: Int? = nil) async {
    guard windowFocus == nil || expectedEpoch != nil else { return }
    guard pendingShare != nil || runningPicture != nil else { return }
    await closeConnection(expectedEpoch: expectedEpoch, reason: "userDisconnected")?.value
  }

  /// A bounded picture loss outlived its bound while the app stayed out of the
  /// foreground. The documented contract ends the picture there, so release
  /// the Mac stream instead of holding it; the route shows its normal closed
  /// recovery. The captured owner and grant are rechecked here after the hop,
  /// so a replacement that advanced either is never closed by this loss.
  /// `closeConnection` still refuses an epoch that already advanced.
  func endAfterPictureSuspension(expectedOwner: Int, grant: PictureGrant?) async {
    // A replacement that advanced the owner or the grant owns its own share:
    // this loss neither closes it nor clears its pause from a stale task.
    guard isCurrent(owner: expectedOwner),
      pictureGrant(owner: expectedOwner) == grant
    else { return }
    guard pendingShare != nil || runningPicture != nil else { return }
    await closeConnection(expectedEpoch: expectedOwner, reason: "appBackgrounded")?.value
  }

  @discardableResult
  private func closeConnection(
    expectedEpoch: Int?, reason: String, message: String? = nil,
    error: MirrorModuleError = .cancelled, startOutcome: StartOutcome? = nil
  ) -> Task<Void, Never>? {
    // A Stop that lands while a close or retry decision is in flight must
    // still be seen by that decision, even when this call cannot act on it.
    if reason == "userDisconnected", expectedEpoch == nil || expectedEpoch == connectEpoch {
      stopRequested = true
    }
    guard !closing, expectedEpoch == nil || connectEpoch == expectedEpoch else { return nil }
    cancelRetry()
    let macId: String
    switch connection {
    case let .connecting(id), let .connected(id, _), let .reconnecting(id, _): macId = id
    case .idle, .closed: return nil
    }
    let retiring = connectionOwner.withLock { $0 }
    let ended = reason == "windowClosed" ? ownerToken.map { Share.ended(reason: reason, endedOwner: $0) } : nil
    releaseRouteGate(retiring.routeAttempt)
    let owner = advanceEpoch()
    if let startOutcome, let attempt = retiring.routeAttempt, let admission = retiring.admission,
      admission.failure == nil, macId.utf8.count <= 1024
    {
      pendingStartOutcome = HomeRouteFailure(
        epoch: owner, admission: admission, macId: macId, attempt: attempt, code: startOutcome.rawValue)
    }
    closing = true
    let close = retireConnection(error: error, ended: ended)
    return Task { @MainActor in
      await close?.value
      guard self.connectEpoch == owner else { return }
      // Release can retire the attempt while close is suspended. Publish only with its winning close.
      if let result = self.pendingStartOutcome, result.epoch == owner, result.admission.failure == nil {
        self.connectionOwner.withLock { $0.startOutcome = result }
      }
      self.pendingStartOutcome = nil
      self.closing = false
      self.connection = .closed(macId: macId, reason: reason, message: message)
    }
  }

  /// Claim the old link and invalidate its writes in the same actor turn.
  /// The unstructured close outlives a cancelled caller or deadline task.
  private func retireConnection(error: MirrorModuleError, ended: Share? = nil) -> Task<Void, Never>? {
    // The stable window belongs to the link that was up: once it retires, a
    // late reset must never rewind the attempt sequence of the next one.
    stableCancel?()
    stableCancel = nil
    unwatchLive?()
    unwatchLive = nil
    transportTurn?.cancel()
    let owned = link
    link = nil
    // A retired link takes its slow-link episode with it: the next sample
    // starts over, and a note on screen never outlives the connection.
    slowLink.reset()
    publishSlowLink(false)
    streamPreferences = nil
    matchRequestSize = nil
    retireAudio()
    audioSuspended = false
    wireTurn = nil
    cancelKeyframeFlush()
    keyframeThrottle.retire()
    offerWait?.timeout.cancel()
    offerWait = nil
    windowList = nil
    artwork.clear()
    pendingCursorStandard = nil
    cursorIsStandard = true
    if cursorSprite != nil {
      cursorSprite = nil
      onCursorShapeChanged?()
    }
    reservedGeneration = nil
    retireControlState()
    // The link is going away: the host releases everything it holds, so no
    // balancing up can or should be sent on a dead connection.
    owedKeyUps.removeAll()
    spentControlIDs.removeAll()
    lastCatalogGeneration = nil
    let hadPicture = lastFrame != nil
    runningPicture = nil
    windowFocus = nil
    _ = updatePictureBinding?(nil)
    lastFrame = nil
    pictureSequence = nil
    picturePresentation = nil
    committedViewport = nil
    windowWait = nil
    share = ended ?? .none
    sources = Sources()
    settleShare(error)
    settleRegrant(error)
    settleInstalledOpen(.couldNotOpen)
    if let waiter = settingsWaiter {
      settingsWaiter = nil
      waiter.timeout.cancel()
      waiter.finish(.failure(error))
    }
    hostSettings = nil
    qualityPins.removeAll()
    _ = onCapturePointerRelease?()
    if hadPicture { onShareEnded?() }
    return owned.map { owned in Task { @MainActor in await owned.close() } }
  }

  /// One measured round trip from the live link, on the main actor. Round
  /// trip only: a still desktop sends no frames but answers pings on time, so
  /// the picture's age is never the input. The decoder's own recovery and the
  /// absence of a live share suppress the verdict instead of blaming the link.
  private func judgeSlowLink(at: Int, rttMillis: Int) {
    let sharing: Bool
    switch share {
    case .sharingScreen, .sharingWindow: sharing = true
    default: sharing = false
    }
    let recovering = (decoder as? MirrorRecoveryReporting)?.isWaitingForKeyframe == true
    publishSlowLink(
      slowLink.sample(at: at, rttMillis: rttMillis, recovering: recovering, sharing: sharing))
  }

  /// One event per change, never a repeat of the same verdict.
  private func publishSlowLink(_ value: Bool) {
    guard value != slowLinkValue else { return }
    slowLinkValue = value
    onSlowLink?(value)
  }

  // MARK: - Reconnect owner

  /// Shown when a retry is denied because the only path would be metered.
  private static let meteredRetryMessage = "Reconnecting would use a metered network."

  /// Whether one drop may start a retry. A host goodbye carries its own
  /// permission; a path that died before the host spoke retries only while
  /// the Home route still admits one.
  private func shouldRetry(_ goodbye: MirrorGoodbye) -> Bool {
    guard !stopRequested else { return false }
    if goodbye.transportLost {
      let selection = connectionOwner.withLock { $0.selection }
      return selection?.canReconnect() == true
    }
    return goodbye.mayReconnect
  }

  /// A retryable drop: keep the route token, admission and selection, show
  /// Reconnecting(n), and dial once the old link closed. `hostReason` is the
  /// Mac's own reason, kept so the final close still says why if the retry
  /// window ends without a link.
  private func closeForRetry(
    expectedEpoch: Int, macId: String, macName: String, routeRequired: Bool, hostReason: String? = nil
  ) {
    guard !closing, connectEpoch == expectedEpoch else { return }
    guard reconnect.allowsOverlayRetry(reconnect.overlayCost()) else {
      _ = closeConnection(expectedEpoch: expectedEpoch, reason: "refused", message: Self.meteredRetryMessage)
      return
    }
    guard retryBudget < reconnect.maxAttempts else {
      _ = closeConnection(expectedEpoch: expectedEpoch, reason: hostReason ?? "networkLost")
      return
    }
    let state = connectionOwner.withLock { $0 }
    let epoch = advanceEpoch(admission: state.admission, routeAttempt: state.routeAttempt)
    connectionOwner.withLock { $0.selection = state.selection }
    retryNeedsRoute = routeRequired
    retryHostReason = hostReason
    retryBudget += 1
    retryAttempt = retryBudget
    // A link up for the whole stable window retries its first drop at once;
    // the Mac's own reason never does.
    let stable = linkOpenedAt.map { $0.duration(to: now()) >= reconnect.stableAfter } ?? false
    let wait = reconnect.waitBefore(attempt: retryAttempt, stableLink: stable && hostReason == nil)
    retryMacId = macId
    retryMacName = macName
    let close = retireConnection(error: .cancelled)
    connection = .reconnecting(macId: macId, attempt: retryAttempt)
    retryClose = close
    armRetry(epoch: epoch, macId: macId, macName: macName, wait: wait)
  }

  private func armRetry(epoch: Int, macId: String, macName: String, wait: Duration) {
    retryCancel?()
    retryFastFired = false
    retryWaiting = true
    retryCancel = retrySchedule(wait) { [weak self] in
      guard let self else { return }
      Task { @MainActor in await self.retryFired(epoch: epoch, macId: macId, macName: macName) }
    }
  }

  /// The cost of the current path, from the module's one path monitor: a
  /// metered path denies the overlay retry, an unmetered one allows it.
  func networkPathCostChanged(metered: Bool) {
    reconnect.overlayCost = { metered ? .metered : .unmetered }
  }

  /// A network path change or a return to the app while a retry waits: dial at
  /// once. A path change is held to the policy's floor and fires once per
  /// change; a return has no floor because the OS coalesces it.
  func networkPathChanged() {
    fastRetry(floorApplies: true)
  }

  func appReturnedToForeground() {
    fastRetry(floorApplies: false)
  }

  private func fastRetry(floorApplies: Bool) {
    guard !closing, retryWaiting, !retryFastFired else { return }
    guard let macId = retryMacId, let macName = retryMacName else { return }
    // The Mac's own answer is never hurried; it stays the same retry.
    guard retryHostReason == nil else { return }
    if floorApplies {
      let at = now()
      guard reconnect.fastRetryAllowed(now: at, lastFast: lastFastRetryAt) else { return }
      lastFastRetryAt = at
    }
    armRetry(epoch: connectEpoch, macId: macId, macName: macName, wait: .zero)
    retryFastFired = true
  }

  private func retryFired(epoch: Int, macId: String, macName: String) async {
    retryWaiting = false
    let blocked = connectEpoch == epoch ? retryBlockedReason() : nil
    guard connectEpoch == epoch, blocked == nil else {
      finishRetry(epoch: epoch, failure: nil, blocked: blocked)
      return
    }
    await retryClose?.value
    let blockedAfterClose = connectEpoch == epoch ? retryBlockedReason() : nil
    guard connectEpoch == epoch, blockedAfterClose == nil else {
      finishRetry(epoch: epoch, failure: nil, blocked: blockedAfterClose)
      return
    }
    let admission = connectionOwner.withLock { $0.admission }
    let selection = connectionOwner.withLock { $0.selection }
    let routeAttempt = connectionOwner.withLock { $0.routeAttempt }
    do {
      let turn = try beginConnect(
        macId: macId, macName: macName, admission: admission, routeAttempt: routeAttempt,
        selection: selection, retrying: true)
      _ = try await turn.value.get()
    } catch {
      let failure = error as? MirrorModuleError ?? MirrorModuleError.connectFailure(error)
      guard connectEpoch == epoch else { return }
      let blockedAfterAttempt = retryBlockedReason()
      if let blockedAfterAttempt {
        finishRetry(epoch: epoch, failure: failure, blocked: blockedAfterAttempt)
      } else if isRetryable(failure), retryAttempt < reconnect.maxAttempts {
        retryBudget += 1
        retryAttempt = retryBudget
        connection = .reconnecting(macId: macId, attempt: retryAttempt)
        armRetry(epoch: epoch, macId: macId, macName: macName, wait: reconnect.delay(retryAttempt))
      } else {
        finishRetry(epoch: epoch, failure: failure)
      }
    }
  }

  /// Why a retry may not proceed, as the terminal reason it maps to.
  private func retryBlockedReason() -> String? {
    if stopRequested || closing { return "userDisconnected" }
    let state = connectionOwner.withLock { $0 }
    if state.admission?.failure != nil { return "userDisconnected" }
    if state.selection?.current() == false { return "userDisconnected" }
    if retryNeedsRoute, state.selection?.canReconnect() != true { return "refused" }
    if !reconnect.allowsOverlayRetry(reconnect.overlayCost()) { return "refused" }
    return nil
  }

  private func isRetryable(_ failure: MirrorModuleError) -> Bool {
    switch failure {
    case .cancelled, .superseded, .notOffered, .notOfferedNote, .offerExpired, .noPicture,
      .homeIdentityUnavailable, .homePinMismatch, .homeProtocolMismatch,
      .appBackgrounded, .moduleInactive, .moduleReplaced, .moduleDestroyed:
      return false
    default:
      return true
    }
  }

  private func armStable() {
    stableCancel?()
    stableCancel = retrySchedule(reconnect.stableAfter) { [weak self] in
      self?.retryAttempt = 0
      self?.retryBudget = 0
    }
  }

  /// End the retry window: no timer survives, and Closed is the last event.
  private func finishRetry(epoch: Int, failure: MirrorModuleError?, blocked: String? = nil) {
    guard connectEpoch == epoch else { return }
    let reason: String
    let message: String?
    if stopRequested {
      reason = "userDisconnected"
      message = nil
    } else if let blocked {
      reason = blocked
      message = failure?.message
    } else if let failure {
      switch failure {
      case .cancelled, .superseded:
        reason = "userDisconnected"
      case .homeRouteUnavailable:
        // A Mac that said it sleeps or restarts is expected to have no route.
        reason = retryHostReason ?? "refused"
      case .homeRouteAmbiguous, .homeIdentityUnavailable, .homePinMismatch, .homeProtocolMismatch:
        reason = "refused"
      default:
        // A retry that began with the Mac's own reason ends still saying it,
        // when the failure itself is only a lost path.
        reason = retryHostReason ?? "networkLost"
      }
      message = failure.message
    } else {
      reason = "networkLost"
      message = nil
    }
    _ = closeConnection(expectedEpoch: epoch, reason: reason, message: message, error: failure ?? .cancelled)
  }

  private func cancelRetry() {
    retryCancel?()
    retryCancel = nil
    stableCancel?()
    stableCancel = nil
    retryClose = nil
    retryNeedsRoute = false
    retryHostReason = nil
    retryMacId = nil
    retryMacName = nil
    retryFastFired = false
    retryWaiting = false
    linkOpenedAt = nil
  }

  @discardableResult
  func expireOfferWait(owner: Int) -> Bool {
    guard let offerWait, isCurrent(owner: owner), offerNow() >= offerWait.deadline else { return false }
    closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered, startOutcome: .offerTimeout)
    return true
  }

  private func receive(_ inbound: MirrorInbound) {
    guard isCurrent(owner: inbound.owner) else { return }
    if inbound.kind == .audio { audio?.sound(inbound.payload); return }
    if inbound.kind == .hostSettings {
      // One message carries both the mic request's fields and the Mac's
      // stream settings: each consumer reads what it knows.
      audio?.settings(inbound.payload)
      receiveHostSettings(inbound.payload)
      return
    }
    if inbound.kind == .textInputFocus {
      // The kind names the message, so the host's own decoder leaves `type`
      // optional here; a malformed payload changes nothing.
      if let focus = MirrorTextInputFocusDecoder.decode(inbound.payload, namedByKind: true) {
        onTextInputFocus?(focus)
      }
      return
    }
    if inbound.kind == .scopedFieldFocus {
      // An unnamed kind routed by its payload shape and the older field hint
      // share this lane; each payload names which it is.
      if let focus = MirrorTextInputFocusDecoder.decode(inbound.payload) {
        onTextInputFocus?(focus)
        return
      }
      guard let lease = controlLease, !lease.singleWindow, focusKeyboardPermits(),
        windowList?.viewerModes?.mirror?.fieldTap == 1,
        let subscription = hostFocusSubscription()
      else { return }
      hostFocus.bridge(for: subscription)?.receiveFieldHint(inbound.payload, controlScope: lease.controlScope)
      return
    }
    if inbound.kind == .windowArtwork {
      receiveWindowArtwork(inbound.payload, owner: inbound.owner)
      return
    }
    if inbound.kind == .windowPicker {
      receiveInstalledOpenReply(inbound.payload)
      return
    }
    if inbound.kind == .cursorKind {
      // The flag for the shape that follows. Kept private: it only says
      // standard or app-owned, and this client changes no Pencil behavior.
      pendingCursorStandard =
        (try? JSONDecoder().decode(MirrorCursorKind.self, from: inbound.payload))?.standard
      return
    }
    if inbound.kind == .cursorShape {
      receiveCursorShape(inbound.payload)
      return
    }
    if inbound.kind == .sharedWindowWait {
      receiveSharedWindowWait(inbound.payload)
      return
    }
    guard inbound.kind == .windowList else { return }
    let list = try? JSONDecoder().decode(MirrorWindowList.self, from: inbound.payload)
    // The deadline also fences a late offer queued ahead of the timeout on MainActor.
    if expireOfferWait(owner: inbound.owner) { return }
    receiveInstalledCatalog(list)
    if viewOnly, isSelectedHomeRoute, let list, list.locked == true || list.offConsole == true {
      // The pinned Home link delivered this catalog for the current epoch.
      // Close through the existing picture/input retirement, not a resumable grant.
      closeConnection(
        expectedEpoch: inbound.owner,
        reason: list.offConsole == true ? "macSessionUnavailable" : "macLocked",
        error: .notOffered)
      return
    }
    if windowFocus != nil {
      if applyWindowState(list, owner: inbound.owner) {
        refreshWindowShareMetadata()
        if let windowList {
          publishWindowSources(windowList)
          if sources.deniedPermission == "screenRecording" {
            share = .none
            artwork.clear()
            settleShare(.notOffered)
          }
        }
      } else {
        closeConnection(expectedEpoch: inbound.owner, reason: "refused", error: .notOffered)
      }
      return
    }
    let single = list?.viewerModes?.singleWindow
    let eligible = single.map { $0.phase == .offered } ?? (list.map(mirrorEligibility)?.share == .viewerMode)
    guard let list, let modes = list.viewerModes, eligible else {
      // A view-only owner retains its first offer until retirement. An empty
      // catalog after that point withdraws the offer, even before a press.
      let first = viewOnly && windowList == nil && pendingShare == nil && runningPicture == nil
      if first, list?.isPreOfferWaitingList == true { return }
      var outcome: StartOutcome?
      if first, let list {
        if list.locked == true || list.offConsole == true { outcome = .screenLocked }
        else if list.isEmptyModeOffer { outcome = .emptyOffer }
      }
      windowList = nil
      artwork.clear()
      reservedGeneration = nil
      // No eligible control catalog is the withdrawal a Stop waits for.
      if let stop = controlStop {
        controlStop = nil
        stop.withdrawalConfirmed = true
        stop.resolve()
      }
      retireControlState()
      if viewOnly || pendingShare != nil || runningPicture != nil {
        closeConnection(
          expectedEpoch: inbound.owner, reason: "refused", error: .notOffered, startOutcome: outcome)
      } else {
        // A waiting viewer keeps the link and publishes why it waits, so the
        // stage can name the Mac's lock instead of a generic offer.
        var waiting = Sources()
        waiting.unavailable = list?.offConsole == true ? "otherUserOnScreen" : list?.locked == true ? "macLocked" : nil
        sources = waiting
      }
      return
    }
    if isSelectedHomeRoute, lastCatalogGeneration != modes.generation {
      // An unused, replaced catalog is not fresh withdrawal evidence.
      guard !spentControlIDs.contains(modes.generation), spentControlIDs.count < 16_384 else {
        closeControlLink()
        return
      }
      if let previous = lastCatalogGeneration { spentControlIDs.insert(previous) }
      lastCatalogGeneration = modes.generation
    }
    offerWait?.timeout.cancel()
    offerWait = nil
    // Before open returns, a selected Home route keeps the first catalog but
    // publishes nothing: Sources must carry the final approval state once.
    if isSelectedHomeRoute, link == nil {
      if let held = windowList {
        guard isSameHomeOffer(held, list) else {
          closeConnection(expectedEpoch: inbound.owner, reason: "refused", error: .notOffered)
          return
        }
      } else {
        windowList = list
      }
      return
    }
    windowList = list
    if modes.mirror?.fieldTap != 1 { hostFocus.bridge?.forgetTap() }
    if modes.generation != reservedGeneration { reservedGeneration = nil }
    applyHostState(modes, owner: inbound.owner)
    guard isCurrent(owner: inbound.owner) else { return }
    applyControlHostState(owner: inbound.owner)
    guard isCurrent(owner: inbound.owner) else { return }
    publishSources()
  }

  /// Kind 226: the shared window's picture stopped moving for a named reason,
  /// or is back (`{}`, the host's nil reason). Only the exact window share can
  /// wait; a malformed body or a reason this build does not know is ignored,
  /// so the last word stands instead of clearing on a guess.
  private func receiveSharedWindowWait(_ payload: Data) {
    guard let message = try? JSONDecoder().decode(MirrorSharedWindowWait.self, from: payload),
      message.reason != windowWait
    else { return }
    windowWait = message.reason
    // Publish at once: the list may be quiet for the whole wait.
    sources.windowWait = message.reason
  }

  /// Kind 16: the Mac's settings, or its answer to this device's change
  /// (`answering` carries the change's token). Nothing here touches the share,
  /// the display or the link: a quality pick restarts the Mac's encoder, not
  /// this connection.
  private func receiveHostSettings(_ payload: Data) {
    guard let settings = parseMirrorHostSettings(payload) else { return }
    hostSettings = settings
    let away = settings.away?.thisConnectionAway == true
    if let waiter = settingsWaiter, settings.answering == waiter.token {
      settingsWaiter = nil
      waiter.timeout.cancel()
      let current = waiter.field.read(settings)
      let applied = current == waiter.target
      if applied && waiter.automatic {
        qualityPins[waiter.field] = nil
      } else if applied {
        qualityPins[waiter.field] = QualityPin(
          value: waiter.target, restore: waiter.away == away ? waiter.restore : nil, away: away)
      } else if let pin = qualityPins[waiter.field], pin.value != current || pin.away != away {
        // A refusal keeps the Mac's own value: a pin survives only while it
        // still names what the Mac runs, in the same domain.
        qualityPins[waiter.field] = nil
      }
      waiter.finish(.success(MirrorQualityAnswer(
        field: waiter.field, requested: waiter.target, applied: applied, settings: settings)))
    } else {
      // A plain host update, or an answer to a request that is no longer
      // waiting: either can move a value or the domain under a pin.
      for field in MirrorQualityField.allCases {
        guard let pin = qualityPins[field] else { continue }
        if pin.value != field.read(settings) || pin.away != away { qualityPins[field] = nil }
      }
      if let waiter = settingsWaiter,
        waiter.restore != waiter.field.read(settings) || waiter.away != away
      {
        waiter.restore = nil
      }
    }
    onHostSettings?(settings)
  }

  /// A route admitted from a saved Mac: one attempt owns the connection.
  private var isSelectedHomeRoute: Bool {
    connectionOwner.withLock { $0.routeAttempt != nil }
  }

  /// Same launch, offer generation, targets and window state: a repeat of the
  /// held catalog, never a substitute decision or a new authority.
  private func isSameHomeOffer(_ held: MirrorWindowList, _ next: MirrorWindowList) -> Bool {
    guard held.launchID == next.launchID, let heldModes = held.viewerModes,
      let nextModes = next.viewerModes
    else { return false }
    return heldModes.generation == nextModes.generation
      && Set(heldModes.offered) == Set(nextModes.offered)
      && heldModes.singleWindow == nextModes.singleWindow
  }

  private var canRequestWindow: Bool {
    guard viewOnly, link != nil, updatePictureBinding != nil, case .connected = connection,
      pendingShare == nil, pendingRegrant == nil, runningPicture == nil,
      windowFocus == nil, windowList?.viewerModes?.singleWindow?.phase == .offered,
      windowList?.viewerModes?.singleWindow?.version == singleWindowVersion,
      reservedGeneration != windowList?.viewerModes?.generation
    else { return false }
    let owner = connectionOwner.withLock { $0 }
    return owner.routeAttempt != nil && owner.admission != nil && owner.admission?.failure == nil
      && owner.selection?.current() == true
  }

  private var audio: MirrorAudio?
  private var audioSuspended = false
  private var audioAppActive: @MainActor () -> Bool = { false }
  var makeAudioDevice: () -> MirrorAudioDevice? = {
    #if os(iOS)
      MirrorAudioEngine()
    #else
      nil
    #endif
  }

  private func retireAudio() {
    let previous = audio
    audio = nil
    audioAppActive = { false }
    previous?.stopAll()
    if sources.mirrorAudio != nil { sources.mirrorAudio = nil }
  }

  private func refreshAudio() {
    guard let picture = runningPicture, picture.windowId == nil, pendingShare == nil,
      windowFocus == nil, let presentation = picturePresentation, presentation == viewCallbackOwner,
      let focus = eligibleControlFocus, isCurrent(owner: picture.owner),
      let list = windowList, let offer = list.mirrorAudio,
      list.isDesktopActive, list.locked != true, list.offConsole != true,
      list.viewerModes?.active == "mirror", list.viewerModes?.mirror?.names(picture) == true,
      offer.version == 1, offer.scope == picture.scope,
      MirrorMirrorGrant.isNonzeroUUID(offer.scope)
    else { retireAudio(); return }
    if audio?.picture != picture || audio?.focus !== focus || audio?.presentation != presentation {
      retireAudio()
      guard let device = makeAudioDevice() else { return }
      audio = MirrorAudio(session: self, picture: picture, presentation: presentation,
        focus: focus, device: device)
    }
    audio?.reconcile(list, offer)
  }

  func audioChanged(_ source: MirrorAudio) {
    guard audio === source, sources.mirrorAudio != source.snapshot else { return }
    sources.mirrorAudio = source.snapshot
  }

  // Admission and focus are held by enqueueWrite at commit. Only the ordinary
  // read path may reacquire those locks.
  private func audioPresentationCurrent(_ source: MirrorAudio) -> Bool {
    audio === source && !audioSuspended && audioAppActive()
      && source.picture == runningPicture && pendingShare == nil
      && picturePresentation == source.presentation && viewCallbackOwner == source.presentation
      && registrationFocus === source.focus && canPresentControl?() == true
  }

  func audioCurrent(_ source: MirrorAudio) -> Bool {
    audioPresentationCurrent(source) && source.focus.isActive && isCurrent(owner: source.picture.owner)
  }

  /// The sound is playback, not input: a brief loss of the presentation (a
  /// screenshot, the notification shade, Control Center) keeps it while the exact
  /// picture, focus and owner are current. A real end, lock, Stop or background
  /// retires the audio object itself (`retireAudio`), so this never outlives them.
  func audioSoundCurrent(_ source: MirrorAudio) -> Bool {
    audio === source && source.picture == runningPicture && pendingShare == nil
      && source.focus.isActive && isCurrent(owner: source.picture.owner)
  }

  func setMirrorAudio(
    owner: String, focus: MirrorRouteFocus, revision: String, feature: String, enabled: Bool,
    isAppActive: @escaping @MainActor () -> Bool
  ) async throws {
    guard ownerToken == owner, let audio, audio.focus === focus, focus === eligibleControlFocus,
      revision == audio.snapshot.revision else { throw MirrorModuleError.superseded }
    guard let feature = MirrorAudio.Feature(rawValue: feature) else { throw MirrorModuleError.notOffered }
    audioAppActive = isAppActive
    try await audio.set(feature, enabled: enabled)
  }

  func writeAudio(
    _ source: MirrorAudio, kind: MirrorWireKind, payload: Data, allowed: @escaping () -> Bool,
    committed: @escaping () -> Void, failed: @escaping () -> Void
  ) {
    guard audioCurrent(source) else { failed(); return }
    enqueueWrite(kind, payload: payload, focus: source.focus, isAppActive: audioAppActive,
      authorize: { session, committing in
        guard session.audioPresentationCurrent(source), allowed() else { return false }
        if committing { committed() }
        return true
      }, onRejected: { _ in failed() }, onFailure: { _ in failed() })
  }

  // End messages contain only the retiring request, never samples. They can
  // still withdraw it after a blur, but cannot cross a connection replacement.
  func endAudio(_ source: MirrorAudio, kind: MirrorWireKind, payload: Data) {
    let owner = source.picture.owner
    guard link != nil, isCurrent(owner: owner) else { return }
    enqueueWrite(kind, payload: payload, authorize: { session, _ in session.ownerIsCurrent(owner) })
  }

  private var onlyDisplay: Bool? {
    guard let lease = controlLease, !lease.singleWindow,
      lease.display == MirrorMirrorGrant.virtualDisplayID,
      let mirror = windowList?.viewerModes?.mirror, mirror.display == lease.display
    else { return nil }
    return mirror.onlyDisplay
  }

  private func publishSources() {
    guard let windowList else { return }
    if windowFocus != nil {
      publishWindowSources(windowList)
      return
    }
    let eligibility = mirrorEligibility(windowList)
    refreshAudio()
    refreshControlRevision()
    let control = controlPhase
    syncSpaces(control: control)
    let keyboard = control == .active && controlKeyboard
      && keyboardPresentation == viewCallbackOwner
    sources = Sources(
      screenOffered: eligibility.share == .viewerMode, displayId: eligibility.displayId,
      displays: eligibility.displays,
      onlyDisplay: control == .active ? onlyDisplay : nil,
      mirrorAudio: audio?.snapshot,
      canControl: eligibility.canControl && (!viewOnly || (control != .unavailable && control != .paused)),
      inputPaused: !viewOnly && eligibility.inputPaused, devicePicker: canRequestWindow,
      controlState: control.sourceState, controlRevision: controlRevision,
      controlHold: controlHold?.rawValue, controlKeyboard: keyboard,
      spaces: spaces.offer, canSelectSpaces: spaces.canSelect, spacesOwnership: spaces.ownership,
      switchingSpace: spaces.switchingSpace,
      hostVersion: windowList.hostVersion,
      deniedPermission: reservedGeneration == windowList.viewerModes?.generation ? nil : windowList.viewerModes?.deniedPermission,
      windowWait: windowWait)
  }

  /// Bind the Spaces state to one attachment and the Mac's current offer.
  /// Only a live whole-display control grant attaches: view-only sees
  /// nothing, and a dedicated window picture has no desktop authority. A
  /// switch of ours suspends input but keeps the attachment and the offer, so
  /// the row can still mark the desktop it is leaving for.
  private func syncSpaces(control: MirrorControlPhase) {
    // A switch keeps its attachment from the write until the new desktop is
    // drawn, so the row and its mark never blink out in between.
    let lease = (control == .active || controlSuspendedForSwitch || spaces.switchMark != nil)
      ? controlLease : nil
    let attachment = lease.flatMap { lease -> MirrorSpacesAttachment? in
      guard !lease.singleWindow else { return nil }
      return MirrorSpacesAttachment(
        session: String(connectEpoch), display: lease.display, grant: lease.controlScope)
    }
    spaces.attach(attachment)
    spaces.publish(attachment == nil ? nil : windowList?.viewerModes?.mirror?.spaces)
  }

  /// The dedicated window link publishes no display: only its own pending
  /// choices and its own scoped control state, in the same shapes a full
  /// display uses.
  private func publishWindowSources(_ list: MirrorWindowList) {
    // A dedicated window picture holds no desktop authority: no Spaces.
    spaces.clear()
    var next = Sources()
    next.hostVersion = list.hostVersion
    next.deniedPermission = list.viewerModes?.deniedPermission
    next.windowWait = windowWait
    if next.deniedPermission == nil, let pending = pendingShare, pending.sent, pending.grant == nil, !pending.choiceSent,
      pending.request.singleWindow == 2,
      let single = list.viewerModes?.singleWindow, single.phase == .pending,
      single.request == pending.request.generation,
      let choices = pending.windowChoices
    {
      next.windowOffer = WindowOffer(
        offerId: pending.request.generation,
        choices: choices.map {
          WindowOffer.Choice(id: $0.id, app: $0.app, title: $0.title.isEmpty ? $0.app : $0.title)
        })
    }
    refreshControlRevision()
    let control = controlPhase
    next.controlState = control.sourceState
    next.controlRevision = controlRevision
    next.controlKeyboard =
      control == .active && controlKeyboard && keyboardPresentation == viewCallbackOwner
    let previous = sources
    if previous != next { sources = next }
    if previous.controlState != next.controlState
      || previous.controlKeyboard != next.controlKeyboard
      || previous.controlRevision != next.controlRevision
    {
      onControlChanged?()
    }
  }

  /// The Mac's list is the live identity of the one granted window. Its app
  /// or title can change while the grant and picture stay the same, so
  /// refresh the published presentation in place: no re-grant, no picture
  /// reset, no new frame id.
  private func refreshWindowShareMetadata() {
    guard case let .sharingWindow(_, _, picture) = share,
      let id = runningPicture?.windowId,
      let window = windowList?.windows.first, window.id == id
    else { return }
    let refreshed = Share.sharingWindow(app: window.appName, title: window.title, picture: picture)
    if share != refreshed { share = refreshed }
  }

  private func applyWindowState(_ list: MirrorWindowList?, owner: Int) -> Bool {
    // A window control lease is bound to one exact grant: only a repeat of
    // that publication keeps it. Anything else retires input before closing.
    if let lease = controlLease, lease.singleWindow {
      guard let list, list.launchID == windowList?.launchID,
        list.windows.first?.bundleID == windowList?.windows.first?.bundleID,
        windowGrantLive(lease, list: list) else {
        retireControlState()
        return false
      }
      windowList = list
      return true
    }
    // A display lease cannot carry across to a window.
    retireControlState()
    guard let list, let single = list.viewerModes?.singleWindow,
      let previous = windowList, previous.launchID == list.launchID,
      single.version == previous.viewerModes?.singleWindow?.version,
      windowFocus?.isActive == true, let request = single.request
    else { return false }

    if previous.viewerModes?.deniedPermission != nil { return previous.viewerModes == list.viewerModes }
    if let accepted = pendingShare?.grant ?? runningPicture {
      guard single.phase == .granted, request == accepted.request,
        single.control == previous.viewerModes?.singleWindow?.control,
        single.windowId == accepted.windowId, single.pictureScope == accepted.scope,
        list.windows.first?.bundleID == previous.windows.first?.bundleID,
        pictureGrant(owner: owner) == accepted
      else { return false }
      windowList = list
      return true
    }

    guard let pending = pendingShare, pending.sent, pending.request.singleWindow != nil,
      request == pending.request.generation, offerNow() < pending.deadline
    else { return false }
    if single.phase == .pending {
      if single.version == 2 {
        guard pending.request.singleWindow == 2 else { return false }
        if let choices = single.choices {
          if let frozen = pending.windowChoices {
            // The choices freeze once published: a replacement is not a repeat.
            guard frozen == choices else { return false }
          } else {
            pendingShare?.windowChoices = choices
            pendingShare?.choicesGeneration = list.viewerModes?.generation
          }
        } else if pending.windowChoices != nil {
          // Published choices cannot silently disappear behind a loading list.
          return false
        }
      } else {
        guard pending.request.singleWindow == 1 else { return false }
      }
      windowList = list
      maybeAskWindowArtwork(list, owner: owner)
      return true
    }
    guard previous.viewerModes?.singleWindow?.phase == .pending,
      single.phase == .granted, let scope = single.pictureScope, let id = single.windowId
    else { return false }
    if single.version == 2 {
      // The one chosen opaque id is the fresh picture scope: no grant before a
      // choice and no grant for a different window.
      guard let chosen = pending.chosenId, pending.choiceSent, chosen == scope
      else { return false }
    }
    let grant = PictureGrant(owner: owner, generation: pending.generation, scope: scope,
      request: request, windowId: id)
    windowList = list
    pendingShare?.grant = grant
    guard updatePictureBinding?(grant) == true else { return false }
    if single.version == 2, single.control == true {
      installWindowControl(grant: grant, pending: pending)
    }
    return true
  }

  /// The live v2 grant a window control lease names. Called outside a write
  /// commit, so focus activity may be read; the commit-safe half below may not.
  private func windowGrantLive(_ lease: MirrorControlLease, list: MirrorWindowList) -> Bool {
    guard windowGrantCurrent(lease, list: list) else { return false }
    return windowFocus?.isActive == true
  }

  /// The commit-safe half: never reacquires the route focus or admission locks
  /// the writer already holds. Identity only, never focus activity.
  private func windowGrantCurrent(_ lease: MirrorControlLease, list: MirrorWindowList) -> Bool {
    guard let modes = list.viewerModes, let single = modes.singleWindow else { return false }
    return single.version == 2 && single.phase == .granted && single.control == true
      && single.request == lease.request && single.pictureScope == lease.controlScope
      && single.windowId == lease.picture.windowId
      && modes.generation == lease.grantedGeneration
      && windowFocus?.id == lease.focusId
  }

  /// Adopt the v2 grant's own scoped input. There is no second consent: the
  /// Mac's `control: true` is the grant, and input still arms only after a
  /// frame admitted past the fence is drawn by the mounted surface.
  private func installWindowControl(grant: PictureGrant, pending: PendingShare) {
    guard let focus = windowFocus, focus.isActive, let fence = admissionSource?(),
      let generation = windowList?.viewerModes?.generation
    else { return }
    controlLease = MirrorControlLease(
      request: pending.request.generation, display: "", picture: grant, controlScope: grant.scope,
      pendingGeneration: pending.choicesGeneration ?? pending.request.generation,
      grantedGeneration: generation, fence: fence, epoch: controlEpoch, focusId: focus.id,
      presentation: viewCallbackOwner, singleWindow: true)
    controlFocus = focus
    controlIsAppActive = pending.isAppActive
  }

  private func applyHostState(_ modes: MirrorViewerModeState, owner: Int) {
    let mirror = modes.active == "mirror" ? modes.mirror : nil
    if let accepted = pendingShare?.grant, mirror?.names(accepted) != true {
      // A positive replacement already retired the running attachment.
      closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
      return
    }
    if let pending = pendingShare, pending.grant == nil, pending.sent,
      ContinuousClock.now < pending.deadline, modes.generation != pending.request.generation
    {
      // A note is the Mac's own explanation; it rides into the failure.
      let noteFailure: MirrorModuleError = modes.spokenNote.map { .notOfferedNote($0) } ?? .notOffered
      if modes.note != nil {
        guard mirror?.pictureScope == runningPicture?.scope,
          mirror?.display == runningPicture?.display, mirror == nil || runningPicture != nil
        else {
          closeConnection(expectedEpoch: owner, reason: "refused", error: noteFailure)
          return
        }
        settleShare(noteFailure)
        if let runningPicture {
          if updatePictureBinding?(runningPicture) == false {
            closeConnection(expectedEpoch: owner, reason: "refused", error: noteFailure)
            return
          }
          enqueueViewport(replay: true)
        } else {
          share = .none
        }
      } else if let mirror, let scope = mirror.pictureScope, scope != runningPicture?.scope,
        matches(mirror, request: pending.request)
      {
        let grant = PictureGrant(
          owner: owner, generation: pending.generation, scope: scope, display: mirror.display)
        pendingShare?.grant = grant
        if updatePictureBinding?(grant) == false {
          closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
          return
        }
        enqueueViewport(replay: true)
      }
    }
    if let pending = pendingRegrant, pending.sent, pending.picture == runningPicture,
      ContinuousClock.now < pending.deadline, modes.generation != pending.request.generation
    {
      if let mirror, mirror.names(pending.picture), matches(mirror, request: pending.request) {
        settleRegrant(nil)
      } else if modes.note != nil {
        settleRegrant(modes.spokenNote.map { .notOfferedNote($0) } ?? .notOffered)
      }
    }
    // Before positive acceptance, both identities of the previous picture
    // must still be active: the same scope on a replacement display is not it.
    if let runningPicture, pendingShare?.grant == nil, mirror?.names(runningPicture) != true {
      closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
    }
  }

  private func matches(_ mirror: MirrorMirrorGrant, request: MirrorViewerModeRequest) -> Bool {
    (request.display == nil || request.display == mirror.display)
      && (request.control == (mirror.controlScope != nil))
  }

  func shareScreen(
    displayId: String?, control: Bool? = nil, preferences: MirrorStreamPreferences? = nil,
    displayFPS: Int = 60, expectedOwner: String? = nil,
    focus: MirrorRouteFocus? = nil, isAppActive: @escaping @MainActor () -> Bool = { true }
  ) async throws {
    try await performShareOperation { id, continuation in
      let selected = connectionOwner.withLock { $0.selection != nil }
      if selected {
        guard expectedOwner != nil, focus != nil else { throw MirrorModuleError.cancelled }
        guard runningPicture != nil || displayId == nil else { throw MirrorModuleError.notOffered }
      }
      if let expectedOwner, ownerToken != expectedOwner { throw MirrorModuleError.superseded }
      if let focus {
        guard focus.isActive, isAppActive() else { throw MirrorModuleError.cancelled }
        guard case let .connected(macId, _) = connection, macId == focus.macId else {
          throw MirrorModuleError.superseded
        }
      }
      let admission = connectionOwner.withLock { $0.admission }
      if let failure = admission?.failure { throw failure }
      guard !viewOnly || control != true else { throw MirrorModuleError.notOffered }
      guard link != nil else { throw MirrorModuleError.notConnected }
      guard windowFocus == nil, pendingShare?.grant == nil else { throw MirrorModuleError.notOffered }
      guard let list = windowList, mirrorEligibility(list).share == .viewerMode,
        var request = mirrorViewerModeRequest(windowList: list, displayId: displayId, control: control ?? false),
        reservedGeneration != request.generation
      else { throw MirrorModuleError.notOffered }
      if selected && runningPicture == nil { request.display = nil }
      if let picture = runningPicture, let modes = list.viewerModes, modes.active == "mirror",
        let mirror = modes.mirror, mirror.names(picture), request.display == mirror.display
      {
        guard pendingShare == nil, pendingRegrant == nil else { throw MirrorModuleError.notOffered }
        let payload = try JSONEncoder().encode(request)
        beginRegrant(id, request: request, picture: picture, payload: payload,
          focus: focus, isAppActive: isAppActive, continuation: continuation)
      } else {
        if request.control != true && preferences == nil { throw MirrorModuleError.notOffered }
        beginShare(id, request: request, preferences: preferences, displayFPS: displayFPS,
          focus: focus, isAppActive: isAppActive, continuation: continuation)
      }
    }
  }

  func shareMacWindow(
    expectedOwner: String, focus: MirrorRouteFocus, isAppActive: @escaping @MainActor () -> Bool
  ) async throws {
    try await performShareOperation { id, continuation in
      guard focus.isActive, isAppActive() else { throw MirrorModuleError.cancelled }
      guard ownerToken == expectedOwner, case let .connected(macId, _) = connection,
        macId == focus.macId else { throw MirrorModuleError.superseded }
      guard canRequestWindow, let generation = windowList?.viewerModes?.generation
      else { throw MirrorModuleError.notOffered }
      let request = MirrorViewerModeRequest(
        generation: generation, mode: "windows", singleWindow: singleWindowVersion)
      beginShare(id, request: request, focus: focus, isAppActive: isAppActive,
        continuation: continuation)
    }
  }

  /// The one choice for a pending v2 window request: owner- and focus-scoped,
  /// sent once as kind 202 on the same dedicated link. The promise resolves
  /// when the choice is handed to the socket; the picture still waits for the
  /// grant and its first frame, so the original macWindow operation stays
  /// pending. Ownerless calls and the legacy picker are refused.
  func shareWindow(
    offerId: String, choiceId: String, expectedOwner: String? = nil,
    focus: MirrorRouteFocus? = nil, isAppActive: @escaping @MainActor () -> Bool = { true }
  ) async throws {
    guard let expectedOwner else { throw MirrorModuleError.notOffered }
    guard ownerToken == expectedOwner else { throw MirrorModuleError.superseded }
    guard let focus else { throw MirrorModuleError.notOffered }
    guard focus.isActive, isAppActive() else { throw MirrorModuleError.cancelled }
    guard case let .connected(macId, _) = connection, macId == focus.macId else {
      throw MirrorModuleError.superseded
    }
    guard let pending = pendingShare, pending.sent, pending.grant == nil, !pending.choiceSent,
      pending.request.singleWindow == 2,
      pending.focus === focus || pending.focus?.id == focus.id,
      offerNow() < pending.deadline,
      offerId == pending.request.generation,
      let single = windowList?.viewerModes?.singleWindow, single.phase == .pending,
      single.request == pending.request.generation,
      let choices = pending.windowChoices, choices.contains(where: { $0.id == choiceId })
    else { throw MirrorModuleError.notOffered }
    let payload = try JSONEncoder().encode(
      MirrorWindowPickerChoice(offer: pending.request.generation, id: choiceId))
    let pendingID = pending.id
    let ticket = ControlWriteTicket()
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      enqueueWrite(
        .windowPicker, payload: payload, focus: focus, isAppActive: isAppActive,
        authorize: { session, committing in
          // The exact pending request, its frozen choices and the live focus
          // again at handoff: a rotated list or a retired route sends nothing.
          guard let live = session.pendingShare, live.id == pendingID, live.sent,
            live.grant == nil, !live.choiceSent, live.request.singleWindow == 2,
            live.request.generation == offerId,
            live.windowChoices?.contains(where: { $0.id == choiceId }) == true,
            session.offerNow() < live.deadline,
            session.windowFocus === focus,
            let current = session.windowList?.viewerModes?.singleWindow,
            current.version == 2, current.phase == .pending, current.request == offerId,
            current.choices == live.windowChoices
          else { return false }
          if committing {
            session.pendingShare?.choiceSent = true
            session.pendingShare?.chosenId = choiceId
            session.clearWindowArtwork()
            ticket.once { continuation.resume() }
          }
          return true
        },
        onRejected: { _ in
          ticket.once { continuation.resume(throwing: MirrorModuleError.notOffered) }
        },
        onFailure: { _ in
          ticket.once { continuation.resume(throwing: MirrorModuleError.timeout) }
        })
    }
    // The choice is handed off: withdraw the offer so it cannot be re-picked.
    if let list = windowList { publishWindowSources(list) }
  }

  func shareWindowId(_ windowId: Int, expectedOwner: String? = nil) async throws {
    if let expectedOwner, ownerToken != expectedOwner { throw MirrorModuleError.superseded }
    throw MirrorModuleError.notOffered
  }

  // MARK: - Window artwork (the kind 202 asks, kind 215 icons and stills)

  /// The pictures kept for the one live choices list, for a screen that mounts late.
  var windowArtwork: [MirrorWindowArtwork] { artwork.accepted }

  /// Seconds left in the opening request whose picture has not been drawn
  /// yet, or nil when no opening is in flight. A surface holding the last
  /// frame never invents a bound of its own: it lets go at this same deadline.
  var pictureOpeningRemaining: TimeInterval? {
    guard let deadline = pendingShare?.deadline else { return nil }
    let left = deadline - offerNow()
    let parts = left.components
    return max(0, TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18)
  }

  private func clearWindowArtwork() {
    artwork.clear()
  }

  /// One ask per published choices list, on the exact-window link only:
  /// after the list arrived, in the foreground, before choose.
  private func maybeAskWindowArtwork(_ list: MirrorWindowList, owner: Int) {
    guard isCurrent(owner: owner), let pending = pendingShare, pending.sent,
      pending.grant == nil, !pending.choiceSent, pending.request.singleWindow == 2,
      let single = list.viewerModes?.singleWindow, single.phase == .pending,
      single.request == pending.request.generation,
      let generation = list.viewerModes?.generation, let choices = single.choices,
      let focus = pending.focus, focus.isActive, pending.isAppActive(),
      offerNow() < pending.deadline
    else { return }
    let ids = choices.map(\.id)
    artwork.begin(offer: pending.request.generation, generation: generation, choices: ids)
    guard let ask = artwork.ask(), let payload = try? JSONEncoder().encode(ask) else { return }
    let offer = ask.offer
    enqueueWrite(
      .windowPicker, payload: payload, focus: focus, isAppActive: pending.isAppActive,
      authorize: { session, _ in
        // The same live request, frozen choices and focus again at handoff:
        // a rotated list, a pick or a retired route sends nothing.
        guard let live = session.pendingShare, live.sent, live.grant == nil,
          !live.choiceSent, live.request.singleWindow == 2,
          live.request.generation == offer, session.offerNow() < live.deadline,
          session.artwork.offer == offer, session.artwork.choices == ids,
          let current = session.windowList?.viewerModes?.singleWindow,
          current.version == 2, current.phase == .pending, current.request == offer
        else { return false }
        return true
      })
  }

  /// One drawn row's still ask, kind 202 with kind "still": only while the
  /// exact live list is on screen, before choose. A doubt anywhere resolves
  /// without sending; a repeat for the same row is ignored.
  func requestWindowStill(offerId: String, choiceId: String) {
    guard artworkIsLive(owner: connectEpoch), offerId == artwork.offer,
      artwork.choices.contains(choiceId),
      let ask = artwork.askStill(choiceId), let payload = try? JSONEncoder().encode(ask),
      let pending = pendingShare, let focus = pending.focus
    else { return }
    let isAppActive = pending.isAppActive
    enqueueWrite(
      .windowPicker, payload: payload, focus: focus, isAppActive: isAppActive,
      authorize: { session, _ in
        // The same live request and the same frozen row again at handoff: a
        // choose, a new list or a retired route sends nothing. Lock-free like
        // the icon ask: this runs inside the admission and focus locks, so it
        // must not re-enter them through isCurrent.
        guard let live = session.pendingShare, live.sent, live.grant == nil,
          !live.choiceSent, live.request.singleWindow == 2,
          live.request.generation == offerId, session.offerNow() < live.deadline,
          session.artwork.offer == offerId,
          session.artwork.choices.contains(choiceId),
          let current = session.windowList?.viewerModes?.singleWindow,
          current.version == 2, current.phase == .pending, current.request == offerId
        else { return false }
        return true
      })
  }

  // MARK: - Installed apps (the kind 202 catalog request and open)

  /// One installed-catalog ask, kind 202 with exactly action and allApps.
  /// Only while the exact live offer is on screen: any doubt sends nothing
  /// and returns an empty list. It waits for the Mac's answer for that same
  /// offer: the rows a window list already carried when it was sent are never
  /// the answer, and only a catalog naming this offer settles it. A real
  /// empty catalog is an empty list, returned once that answer arrives.
  func requestInstalledApps(offerId: String) async -> [MirrorInstalledCatalog.App] {
    guard installedOfferIsLive(offerId: offerId), let pending = pendingShare,
      let focus = pending.focus,
      let payload = try? JSONEncoder().encode(MirrorInstalledCatalogRequest()),
      installedCatalogWaiter == nil
    else { return [] }
    let isAppActive = pending.isAppActive
    return await withCheckedContinuation { continuation in
      let waiter = InstalledCatalogWaiter(offer: offerId, continuation: continuation)
      installedCatalogWaiter = waiter
      waiter.timeout = Task { @MainActor [weak self] in
        do { try await ContinuousClock().sleep(for: Self.installedCatalogDeadline) } catch { return }
        self?.settleInstalledCatalog([])
      }
      enqueueWrite(
        .windowPicker, payload: payload, focus: focus, isAppActive: isAppActive,
        authorize: { session, _ in
          // The same live request again at handoff: a choose, a new list or a
          // retired route sends nothing. Lock-free like the artwork asks: this
          // runs inside the admission and focus locks.
          guard let live = session.pendingShare, live.sent, live.grant == nil,
            !live.choiceSent, live.request.singleWindow == 2,
            live.request.generation == offerId, session.offerNow() < live.deadline,
            session.installedCatalogWaiter === waiter,
            let current = session.windowList?.viewerModes?.singleWindow,
            current.version == 2, current.phase == .pending, current.request == offerId
          else { return false }
          return true
        },
        onRejected: { session in session.settleInstalledCatalog([]) },
        onFailure: { session in session.settleInstalledCatalog([]) })
    }
  }

  /// One installed row's open ask, kind 202 with exactly action, offer and id.
  /// Both ids are canonical nonzero lowercase UUIDs that differ and the live
  /// offer must still list the row: any doubt sends nothing and answers
  /// couldNotOpen. The Mac's one reply resolves the answer; a malformed or
  /// missing reply is couldNotOpen. It opens no stream, takes no focus and
  /// switches no desktop.
  func openInstalledApp(offerId: String, choiceId: String) async -> MirrorInstalledOpenAnswer {
    guard installedOfferIsLive(offerId: offerId),
      windowList?.installedApps?.offer == offerId,
      windowList?.installedApps?.choices.contains(where: { $0.id == choiceId }) == true,
      let ask = MirrorInstalledOpenRequest.make(offer: offerId, id: choiceId),
      let payload = try? JSONEncoder().encode(ask),
      let pending = pendingShare, let focus = pending.focus,
      installedOpen == nil
    else { return .couldNotOpen }
    let isAppActive = pending.isAppActive
    return await withCheckedContinuation { continuation in
      let waiter = InstalledOpenWaiter(
        offer: offerId, id: choiceId, continuation: continuation)
      installedOpen = waiter
      waiter.timeout = Task { @MainActor [weak self] in
        do { try await ContinuousClock().sleep(for: Self.installedOpenDeadline) } catch { return }
        self?.settleInstalledOpen(.couldNotOpen)
      }
      enqueueWrite(
        .windowPicker, payload: payload, focus: focus, isAppActive: isAppActive,
        authorize: { session, _ in
          // The exact live offer and the same frozen row again at handoff.
          guard let live = session.pendingShare, live.sent, live.grant == nil,
            !live.choiceSent, live.request.singleWindow == 2,
            live.request.generation == offerId, session.offerNow() < live.deadline,
            session.windowList?.installedApps?.offer == offerId,
            session.windowList?.installedApps?.choices.contains(where: { $0.id == choiceId }) == true,
            let current = session.windowList?.viewerModes?.singleWindow,
            current.version == 2, current.phase == .pending, current.request == offerId
          else { return false }
          return true
        },
        onRejected: { session in session.settleInstalledOpen(.couldNotOpen) },
        onFailure: { session in session.settleInstalledOpen(.couldNotOpen) })
    }
  }

  /// How long one open waits for the Mac's kind 202 reply.
  private static let installedOpenDeadline: Duration = .seconds(10)

  private final class InstalledOpenWaiter {
    let offer: String
    let id: String
    let continuation: CheckedContinuation<MirrorInstalledOpenAnswer, Never>
    var timeout: Task<Void, Never>?

    init(
      offer: String, id: String,
      continuation: CheckedContinuation<MirrorInstalledOpenAnswer, Never>
    ) {
      self.offer = offer
      self.id = id
      self.continuation = continuation
    }
  }

  private var installedOpen: InstalledOpenWaiter?

  /// The exact live offer: a sent v2 window request still pending, in the
  /// foreground, before choose and inside its deadline, named by `offerId`.
  /// Lock-taking: call it outside the admission and focus locks.
  private func installedOfferIsLive(offerId: String) -> Bool {
    guard isCurrent(owner: connectEpoch), let pending = pendingShare, pending.sent,
      pending.grant == nil, !pending.choiceSent, pending.request.singleWindow == 2,
      let focus = pending.focus, focus.isActive, pending.isAppActive(),
      offerNow() < pending.deadline, pending.request.generation == offerId,
      let single = windowList?.viewerModes?.singleWindow,
      single.version == 2, single.phase == .pending, single.request == offerId
    else { return false }
    return true
  }

  /// Kind 202, in: the Mac's one reply to the open ask. A catalog is the
  /// installed list's answer, not this open's, so it settles nothing. A valid
  /// reply for another offer or row is stale and dropped; a malformed answer
  /// settles the pending ask couldNotOpen.
  private func receiveInstalledOpenReply(_ payload: Data) {
    guard installedOpen != nil, let inbound = MirrorInstalledInbound.parse(payload) else { return }
    switch inbound {
    case .catalog:
      return
    case .open(let reply):
      guard let reply else {
        settleInstalledOpen(.couldNotOpen)
        return
      }
      guard let waiting = installedOpen, waiting.offer == reply.offer, waiting.id == reply.id
      else { return }
      settleInstalledOpen(MirrorInstalledOpenAnswer(reply))
    }
  }

  /// Resolves the pending open once; later replies, timeouts or closes are
  /// no-ops.
  private func settleInstalledOpen(_ answer: MirrorInstalledOpenAnswer) {
    guard let waiting = installedOpen else { return }
    installedOpen = nil
    waiting.timeout?.cancel()
    waiting.continuation.resume(returning: answer)
  }

  /// How long one catalog ask waits for the Mac's answer for its offer.
  private static let installedCatalogDeadline: Duration = .seconds(10)

  private final class InstalledCatalogWaiter {
    let offer: String
    let continuation: CheckedContinuation<[MirrorInstalledCatalog.App], Never>
    var timeout: Task<Void, Never>?

    init(
      offer: String,
      continuation: CheckedContinuation<[MirrorInstalledCatalog.App], Never>
    ) {
      self.offer = offer
      self.continuation = continuation
    }
  }

  private var installedCatalogWaiter: InstalledCatalogWaiter?

  /// The installed catalog rides the window list: the section that names the
  /// waiting offer answers it, and a real empty one answers too. Rows already
  /// on the list when the ask was sent never do; a catalog for another offer,
  /// a withdrawn offer or a doubt settles nothing but empty.
  private func receiveInstalledCatalog(_ list: MirrorWindowList?) {
    guard let waiting = installedCatalogWaiter else { return }
    guard installedOfferIsLive(offerId: waiting.offer) else {
      settleInstalledCatalog([])
      return
    }
    if let catalog = list?.installedApps {
      settleInstalledCatalog(catalog.offer == waiting.offer ? catalog.choices : [])
      return
    }
    // No catalog on this list: only one that still names the same pending
    // offer keeps the ask waiting.
    guard let single = list?.viewerModes?.singleWindow,
      single.version == 2, single.phase == .pending, single.request == waiting.offer
    else {
      settleInstalledCatalog([])
      return
    }
  }

  /// Resolves the pending catalog ask once; later catalogs, timeouts or
  /// closes are no-ops.
  private func settleInstalledCatalog(_ apps: [MirrorInstalledCatalog.App]) {
    guard let waiting = installedCatalogWaiter else { return }
    installedCatalogWaiter = nil
    waiting.timeout?.cancel()
    waiting.continuation.resume(returning: apps)
  }

  /// Kind 215 on the window link: bounded, validated, decoded off the main
  /// actor and dropped on any doubt. It never closes the link and is never an
  /// error; a late picture after choose, Stop or a new list is dropped quietly.
  private func receiveWindowArtwork(_ payload: Data, owner: Int) {
    guard artworkIsLive(owner: owner), let image = artwork.reserve(payload) else { return }
    Task.detached(priority: .userInitiated) {
      let decodes = decodesWindowArtwork(image.image, kind: image.kind)
      await MainActor.run { [weak self] in
        guard let self else { return }
        guard decodes else {
          self.artwork.release(image)
          return
        }
        // The list may have moved while the decode ran: no picture crosses then,
        // and the pictures of a newer list stay.
        guard self.artworkIsLive(owner: owner) else { return }
        if let accepted = self.artwork.commit(image) { self.onWindowArtwork?(accepted) }
      }
    }
  }

  /// The exact live list this icon belongs to: the sent pending request, the
  /// frozen choices, the foreground focus and the request's own deadline.
  private func artworkIsLive(owner: Int) -> Bool {
    guard isCurrent(owner: owner), let pending = pendingShare, pending.sent,
      pending.grant == nil, !pending.choiceSent, pending.request.singleWindow == 2,
      let focus = pending.focus, focus.isActive, pending.isAppActive(),
      offerNow() < pending.deadline, let offer = artwork.offer,
      offer == pending.request.generation,
      let single = windowList?.viewerModes?.singleWindow,
      single.phase == .pending, single.request == offer
    else { return false }
    return true
  }

  /// Kind 14: the Mac's pointer. The body is bounded and validated before the
  /// PNG becomes an image; any doubt keeps the shape already shown.
  private func receiveCursorShape(_ payload: Data) {
    let standard = pendingCursorStandard ?? true
    pendingCursorStandard = nil
    guard let shape = MirrorCursorShape.decode(payload) else {
      Self.cursorLog.error("Ignored a malformed cursor shape (\(payload.count) bytes)")
      return
    }
    guard let image = cursorImage(shape.png) else {
      Self.cursorLog.error("Ignored a cursor shape whose PNG does not decode")
      return
    }
    cursorSprite = MirrorCursorSprite(
      image: image,
      hotspot: CGPoint(x: shape.hotspot.x, y: shape.hotspot.y),
      size: CGSize(width: shape.size.width, height: shape.size.height))
    cursorIsStandard = standard
    onCursorShapeChanged?()
  }

  /// The largest cursor bitmap accepted: far over any real cursor.
  private static let maxCursorPixels = 4096

  /// One bounded cursor PNG. ImageIO reads the size first so a hostile header
  /// never allocates a huge bitmap, and caching stays off.
  private func cursorImage(_ png: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil),
      CGImageSourceGetCount(source) == 1,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      (1...Self.maxCursorPixels).contains(width),
      (1...Self.maxCursorPixels).contains(height)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(
      source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
  }

  private func performShareOperation(
    _ admit: (UUID, CheckedContinuation<Void, Error>) throws -> Void
  ) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        do { try admit(id, continuation) }
        catch { continuation.resume(throwing: error) }
      }
    } onCancel: {
      Task { @MainActor in self.cancelOperation(id) }
    }
  }

  private func cancelOperation(_ id: UUID) {
    if pendingShare?.id == id {
      closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")
    } else if pendingRegrant?.id == id {
      settleRegrant(.cancelled)
    }
  }

  func registerControlFocus(_ focus: MirrorRouteFocus?) {
    guard focus !== registrationFocus, focus?.isActive != false else { return }
    registrationFocus = focus
    publishControlChange()
  }

  private var eligibleControlFocus: MirrorRouteFocus? {
    guard let focus = registrationFocus, focus.isActive,
      case let .connected(macId, _) = connection, macId == focus.macId else { return nil }
    return focus
  }

  func retireRouteFocus(_ focus: MirrorRouteFocus) {
    if registrationFocus === focus { registrationFocus = nil }
    defer { publishControlChange() }
    if windowFocus === focus {
      closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")
      return
    }
    // Blur retires control before the asynchronous route release: the focus
    // is already inactive, and the epoch bump kills queued writes now.
    if controlFocus === focus || controlAsk?.focus === focus || controlStop?.focus === focus {
      closeControlLink()
      return
    }
    if let pending = pendingShare, pending.focus === focus, !pending.sent {
      if reservedGeneration == pending.request.generation { reservedGeneration = nil }
      settleShare(.cancelled)
      if runningPicture == nil { share = .none }
      else { enqueueViewport(replay: true) }
      publishSources()
    }
    if let pending = pendingRegrant, pending.focus === focus, !pending.sent {
      settleRegrant(.cancelled)
    }
  }

  private func beginShare(
    _ id: UUID, request: MirrorViewerModeRequest, preferences: MirrorStreamPreferences? = nil,
    displayFPS: Int = 60, focus: MirrorRouteFocus?, isAppActive: @escaping @MainActor () -> Bool,
    continuation: CheckedContinuation<Void, Error>
  ) {
    guard controlAsk == nil, controlLease == nil, controlStop == nil else {
      continuation.resume(throwing: MirrorModuleError.notOffered)
      return
    }
    settleRegrant(.superseded)
    settleShare(.superseded)
    reservedGeneration = request.generation
    shareGeneration += 1
    let owner = connectEpoch
    let window = request.singleWindow != nil
    if window { windowFocus = focus }
    else if request.control != true {
      streamPreferences = preferences
      self.displayFPS = displayFPS
    }
    let deadline = window ? offerNow() + .seconds(65) : ContinuousClock.now + .seconds(10)
    let timeout = Task { @MainActor [weak self] in
      do { try await ContinuousClock().sleep(until: deadline) } catch { return }
      guard let self, let pending = self.pendingShare, pending.id == id else { return }
      if let focus, !pending.sent, !focus.isActive {
        self.retireRouteFocus(focus)
        return
      }
      self.closeConnection(expectedEpoch: owner, reason: "timeout", error: .timeout)
    }
    pendingShare = PendingShare(
      id: id, generation: shareGeneration, request: request,
      deadline: deadline, continuation: continuation, timeout: timeout, focus: focus,
      isAppActive: isAppActive)
    retireAudio()
    windowWait = nil
    if window { sources = Sources() }
    else {
      sources.deniedPermission = nil
      if sources.devicePicker { sources.devicePicker = false }
    }
    if runningPicture == nil { share = .starting(target: window ? "window" : "screen") }
    enqueueShare()
  }

  // A queued payload is immutable. A changed choice queues a replacement
  // under the same pending id and deadline, and fences the previous bytes.
  private func enqueueShare() {
    guard let pending = pendingShare, !pending.sent else { return }
    let id = pending.id
    let owner = connectEpoch
    var request = pending.request
    let window = request.singleWindow != nil
    let needsLimits = !window && request.control != true
    let preferences = needsLimits ? streamPreferences : nil
    if needsLimits {
      guard let preferences else { return }
      request.fps = preferences.fps(on: displayFPS)
      request.autoFPS = preferences.autoFPS
      request.maxStreamLongEdge = preferences.longEdge
      if let match = matchRequestWH(
        matchRequestSize?.owner == connectEpoch ? matchRequestSize?.size : nil,
        pane: pane?.size,
        for: request.display
      ) {
        request.w = match.w
        request.h = match.h
      }
    }
    guard let payload = try? JSONEncoder().encode(request) else {
      settleShare(.notOffered)
      return
    }
    func current(_ session: MirrorSession) -> Bool {
      session.pendingShare?.id == id && session.pendingShare?.sent == false
        && (!needsLimits || (session.streamPreferences == preferences
          && preferences?.fps(on: session.displayFPS) == request.fps))
    }
    let focus = pending.focus
    let isAppActive = pending.isAppActive
    enqueueWrite(.viewerModeRequest, payload: payload, focus: focus, isAppActive: isAppActive, authorize: { session, committing in
      guard current(session),
        (window ? session.offerNow() : ContinuousClock.now) < pending.deadline,
        pending.request.generation == session.windowList?.viewerModes?.generation
      else { return false }
      if committing {
        session.pendingShare?.sent = true
        session.pendingShare?.lastSentPreferences = preferences
      }
      return true
    }, onFailure: { session in
      guard let live = session.pendingShare, live.id == id, live.sent || current(session) else { return }
      if let focus, !focus.isActive || !isAppActive() {
        session.retireRouteFocus(focus)
        if session.pendingShare?.id != id { return }
      }
      session.closeConnection(expectedEpoch: owner, reason: "timeout", error: .timeout)
    })
  }

  private func beginRegrant(
    _ id: UUID, request: MirrorViewerModeRequest, picture: PictureGrant, payload: Data,
    focus: MirrorRouteFocus?, isAppActive: @escaping @MainActor () -> Bool,
    continuation: CheckedContinuation<Void, Error>
  ) {
    guard controlAsk == nil, controlLease == nil, controlStop == nil else {
      continuation.resume(throwing: MirrorModuleError.notOffered)
      return
    }
    reservedGeneration = request.generation
    let deadline = ContinuousClock.now + .seconds(10)
    let timeout = Task { @MainActor [weak self] in
      do { try await ContinuousClock().sleep(until: deadline) } catch { return }
      guard let self, let pending = self.pendingRegrant, pending.id == id else { return }
      if let focus, !pending.sent, !focus.isActive {
        self.retireRouteFocus(focus)
        return
      }
      self.settleRegrant(.timeout)
    }
    pendingRegrant = PendingRegrant(
      id: id, request: request, picture: picture,
      deadline: deadline, continuation: continuation, timeout: timeout, focus: focus)
    enqueueWrite(.viewerModeRequest, payload: payload, focus: focus, isAppActive: isAppActive, authorize: { session, committing in
      guard let pending = session.pendingRegrant, pending.id == id, !pending.sent,
        pending.picture == session.runningPicture, ContinuousClock.now < pending.deadline,
        pending.request.generation == session.windowList?.viewerModes?.generation
      else { return false }
      if committing { session.pendingRegrant?.sent = true }
      return true
    }, onFailure: { session in
      guard session.pendingRegrant?.id == id, let focus, !focus.isActive || !isAppActive() else { return }
      session.retireRouteFocus(focus)
    })
  }

  private func settleShare(_ error: MirrorModuleError?) {
    guard let pending = pendingShare else { return }
    pendingShare = nil
    settleInstalledCatalog([])
    pending.timeout.cancel()
    if let error { pending.continuation.resume(throwing: error) }
    else { pending.continuation.resume() }
  }

  private func settleRegrant(_ error: MirrorModuleError?) {
    guard let pending = pendingRegrant else { return }
    pendingRegrant = nil
    if !pending.sent, reservedGeneration == pending.request.generation { reservedGeneration = nil }
    pending.timeout.cancel()
    if let error { pending.continuation.resume(throwing: error) }
    else { pending.continuation.resume() }
  }

  private func enqueueWrite(
    _ kind: MirrorWireKind, payload: Data?, focus: MirrorRouteFocus? = nil,
    isAppActive: @escaping @MainActor () -> Bool = { true },
    balancesCommittedHold: Bool = false,
    move: PendingControlMove? = nil,
    onSent: (() -> Void)? = nil,
    authorize: @escaping (MirrorSession, _ committing: Bool) -> Bool,
    onRejected: ((MirrorSession) -> Void)? = nil,
    onFailure: ((MirrorSession) -> Void)? = nil
  ) {
    guard let owned = link else {
      onRejected?(self)
      return
    }
    let owner = connectEpoch
    let previous = wireTurn
    wireTurn = Task { @MainActor [weak self] in
      await previous?.value
      guard let self else { return }
      // Once handed to the transport the payload is immutable. A later
      // sample needs its own turn, even if this send is still suspended.
      if let move, pendingControlMove === move { pendingControlMove = nil }
      guard self.isCurrent(owner: owner), self.link === owned else {
        onRejected?(self)
        return
      }
      guard authorize(self, false) else {
        onRejected?(self)
        return
      }
      do {
        try await owned.send(kind: kind, payload: move?.payload ?? payload, commit: { [weak self] write in
          guard let self, self.link === owned else { return false }
          let current = self.connectionOwner.withLock { $0 }
          guard current.epoch == owner else { return false }

          @MainActor func commit() -> Bool {
            guard current.selection?.current() != false, authorize(self, true) else { return false }
            write()
            return true
          }

          if let focus {
            // A release that balances a hold already on the wire goes out even
            // when the app is inactive: refusing it strands the key or button
            // on the Mac, and the transport reports a refused commit as an
            // unauthorized disconnect. The write's own authorize still proves
            // the hold reached the wire; every new input keeps the check.
            guard balancesCommittedHold || isAppActive() else { return false }
            return focus.whileActive {
              if let admission = current.admission { return admission.whileActive { commit() } }
              return commit()
            }
          }
          if let admission = current.admission { return admission.whileActive { commit() } }
          return commit()
        })
        onSent?()
      } catch {
        onFailure?(self)
      }
    }
  }

  /// Ask the Mac for one keyframe under the exact picture, through the one
  /// kind-44 floor: one write a second, a lift never taken over a recovery,
  /// and a recovery that waits for the next opening instead of being lost.
  /// The write commit already runs inside the admission lock, so its check
  /// stays commit-safe: owner identity, selection and the grant, never
  /// `Admission.failure`.
  func requestKeyframe(origin: PictureGrant, reason: MirrorKeyframeReason = .recovery) {
    let now = DispatchTime.now().uptimeNanoseconds
    switch keyframeThrottle.offer(grant: origin, reason: reason, now: now) {
    case .write:
      cancelKeyframeFlush()
      writeKeyframeRequest(origin: origin, reason: reason)
    case let .wait(at):
      armKeyframeFlush(origin: origin, at: at)
    case .drop:
      break
    }
  }

  /// The one kind-44 write; the grant check at send time retires a moved picture.
  private func writeKeyframeRequest(origin: PictureGrant, reason: MirrorKeyframeReason) {
    enqueueWrite(.keyframeRequest, payload: nil, authorize: { session, committing in
      guard session.ownerIsCurrent(origin.owner),
        session.pictureForAdmittedOwner(origin.owner) == origin
      else { return false }
      guard committing else { return true }
      let now = DispatchTime.now().uptimeNanoseconds
      if session.keyframeThrottle.commit(now: now) { return true }
      // The wire opened late: keep a recovery pending for the next opening; a lift is dropped.
      if reason == .recovery, let at = session.keyframeThrottle.nextOpening() {
        session.keyframeThrottle.reserve(at: at)
        session.armKeyframeFlush(origin: origin, at: at)
      }
      return false
    })
  }

  /// The recovery ask the floor deferred, delivered at its next opening. One
  /// flush per opening: a lift that arrives meanwhile neither replaces it nor
  /// posts a second one.
  private func armKeyframeFlush(origin: PictureGrant, at: UInt64) {
    if keyframeFlushAt == at, keyframeFlush != nil { return }
    cancelKeyframeFlush()
    keyframeFlushAt = at
    let now = DispatchTime.now().uptimeNanoseconds
    let delay = at > now ? DispatchTimeInterval.nanoseconds(Int(at - now)) : .nanoseconds(0)
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.keyframeFlush = nil
      self.keyframeFlushAt = nil
      guard self.pictureForAdmittedOwner(origin.owner) == origin else {
        self.keyframeThrottle.retire()
        return
      }
      self.requestKeyframe(origin: origin, reason: .recovery)
    }
    keyframeFlush = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func cancelKeyframeFlush() {
    keyframeFlush?.cancel()
    keyframeFlush = nil
    keyframeFlushAt = nil
  }

  /// The one keyframe ask after a pinch settles sharper than fit: the same
  /// kind-44 write the decoder's recovery uses, aimed at the picture on screen.
  func requestPictureKeyframe(isCurrent: @escaping @MainActor () -> Bool) {
    // The view's current-picture check runs before the ask; the write's own
    // authorize (owner, selection, grant) stays the commit-safe check.
    guard let grant = pendingShare?.grant ?? runningPicture, isCurrent() else { return }
    requestKeyframe(origin: grant, reason: .lift)
  }

  /// The adapter may tag new media only with a grant from this owner; the
  /// surface acknowledges that exact tag after accepting a decoded pixel.
  func pictureGrant(owner: Int) -> PictureGrant? {
    guard isCurrent(owner: owner) else { return nil }
    return pictureForAdmittedOwner(owner)
  }

  // The writer already holds the admission lock during its final check.
  private func pictureForAdmittedOwner(_ owner: Int) -> PictureGrant? {
    guard link != nil, let modes = windowList?.viewerModes else { return nil }
    if let windowFocus {
      guard windowFocus.isActive, let single = modes.singleWindow, single.phase == .granted,
        let grant = pendingShare?.grant ?? runningPicture,
        grant.owner == owner, grant.scope == single.pictureScope,
        grant.windowId == single.windowId, grant.request == single.request
      else { return nil }
      if let pendingShare, offerNow() >= pendingShare.deadline { return nil }
      return grant
    }
    guard modes.active == "mirror", let mirror = modes.mirror else { return nil }
    if let pendingShare {
      guard ContinuousClock.now < pendingShare.deadline, let grant = pendingShare.grant,
        grant.owner == owner, mirror.names(grant) else { return nil }
      return grant
    }
    guard let runningPicture, runningPicture.owner == owner, mirror.names(runningPicture)
    else { return nil }
    return runningPicture
  }

  @discardableResult
  func surfaceAccepted(_ grant: PictureGrant, sequence: UInt64, size: MirrorGeometry.Size) -> Bool {
    guard pictureGrant(owner: grant.owner) == grant,
      size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0
    else { return false }
    // A frame is the picture moving again: the wait and its note end here even
    // if the Mac's own "back" message never arrived.
    if windowWait != nil {
      windowWait = nil
      sources.windowWait = nil
    }
    // This registration's surface has now shown a frame of this picture.
    let previousPresentation = picturePresentation
    // An ACK proves the picture was presented, not that control can be
    // presented right now: a background or locked scene must not forget the
    // registration, or the resume after the loss could never match it.
    // Every control path rechecks canPresentControl at its own gate.
    if canPresentControl?() == true { picturePresentation = viewCallbackOwner }
    defer {
      if previousPresentation != picturePresentation { publishControlChange() }
    }
    // Before any same-size early return: a frame admitted past the approval
    // fence is what arms input, not merely a newer sequence.
    armControl(if: grant, sequence: sequence)
    let target: AppShareMirrorView.ShareTarget
    let confirmed: Share
    if let id = grant.windowId {
      guard let window = windowList?.windows.first, window.id == id else { return false }
      target = .window
      confirmed = .sharingWindow(app: window.appName, title: window.title, picture: size)
    } else {
      target = .screen
      // The accepted display is what the admitted request named; a later
      // resize keeps the live one. Without it, two equal-sized displays
      // share one Share value and a display switch never publishes.
      let display: String? =
        pendingShare?.request.display
        ?? {
          if case let .sharingScreen(existing, _) = share { return existing }
          return nil
        }()
      confirmed = .sharingScreen(displayId: display, picture: size)
    }
    if pendingShare != nil {
      let id = frameId
      frameId += 1
      runningPicture = grant
      audioSuspended = false
      pictureSequence = sequence
      lastFrame = (id, size, target)
      settleShare(nil)
      share = confirmed
      guard pictureGrant(owner: grant.owner) == grant else { return true }
      enqueueViewport(replay: true)
      onFirstFrame?(id, size, target)
      // The first drawn frame is what makes an offered control path usable.
      publishControlChange()
    } else if let last = lastFrame, let pictureSequence, sequence > pictureSequence {
      self.pictureSequence = sequence
      let resized = last.size != size
      if resized { lastFrame = (last.id, size, last.target) }
      // A display switch with identical dimensions is still a new share, and
      // a granted window can change its app or title without a resize:
      // refresh the presentation in place, never the grant or the picture.
      if share != confirmed { share = confirmed }
      if resized, pictureGrant(owner: grant.owner) == grant { onPictureSizeChanged?(last.id, size) }
    }
    return true
  }

  func streamPreferencesDidChange(_ preferences: MirrorStreamPreferences?, owner: Int) {
    guard owner == connectEpoch, link != nil, windowFocus == nil,
      pendingShare != nil || runningPicture != nil, preferences != streamPreferences
    else { return }
    streamPreferences = preferences
    if pendingShare?.sent == false, pendingShare?.request.control == false { enqueueShare() }
    else { enqueueViewport() }
  }

  /// The resting picture slot JS laid out. It sizes a fresh Match display
  /// only; the live pane still sizes input (kind 9).
  func matchRequestSizeDidChange(_ size: MirrorGeometry.Size?, owner: Int) {
    guard owner == connectEpoch else { return }
    matchRequestSize = size.map { (size: $0, owner: owner) }
  }

  func paneDidChange(_ size: MirrorGeometry.Size, displayFPS: Int, localCursor: Bool) {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
    pane = (.init(width: min(max(size.width, 1), 16384), height: min(max(size.height, 1), 16384)),
      localCursor)
    let previous = self.displayFPS
    self.displayFPS = displayFPS
    if pendingShare?.sent == false, pendingShare?.request.control == false {
      if streamPreferences?.fps(on: previous) != streamPreferences?.fps(on: displayFPS) {
        enqueueShare()
      }
    } else {
      enqueueViewport()
    }
  }

  /// The screen behind this session changed without a pane resize: its window
  /// moved between Stage Manager screens, or that screen's mode changed. Re-ask
  /// at the new rate so the Mac never sends frames this screen cannot show.
  func displayFPSDidChange(_ displayFPS: Int) {
    guard displayFPS > 0 else { return }
    let previous = self.displayFPS
    self.displayFPS = displayFPS
    guard previous != displayFPS else { return }
    if pendingShare?.sent == false, pendingShare?.request.control == false {
      if streamPreferences?.fps(on: previous) != streamPreferences?.fps(on: displayFPS) {
        enqueueShare()
      }
    } else {
      enqueueViewport()
    }
  }

  private func viewport(for picture: PictureGrant) -> MirrorViewportMessage? {
    guard let pane, let streamPreferences else { return nil }
    if let pendingShare {
      guard let sent = pendingShare.lastSentPreferences, sent != streamPreferences else { return nil }
    }
    var message = mirrorViewportMessage(
      pane: pane.size, localCursor: pane.localCursor, displayFPS: displayFPS, preferences: streamPreferences)
    message.mirrorPictureScope = picture.scope
    return message
  }

  private func enqueueViewport(replay: Bool = false) {
    if replay { committedViewport = nil }
    guard windowFocus == nil, let picture = pictureForAdmittedOwner(connectEpoch), picture.windowId == nil,
      let message = viewport(for: picture), committedViewport != message,
      let payload = try? JSONEncoder().encode(message)
    else { return }
    let pendingID = pendingShare?.id
    let preferences = streamPreferences
    enqueueWrite(.viewport, payload: payload, authorize: { session, committing in
      guard session.pendingShare?.id == pendingID, session.pictureForAdmittedOwner(picture.owner) == picture,
        session.streamPreferences == preferences, session.viewport(for: picture) == message,
        session.committedViewport != message
      else { return false }
      if committing {
        session.committedViewport = message
        session.pendingShare?.lastSentPreferences = preferences
      }
      return true
    })
  }

  // MARK: - Mac-approved control (331 control; merge block)

  /// One ask in flight. It owns the request generation R, the exact display
  /// and picture it was made for, the single fixed deadline, the route focus
  /// and mounted presentation that admitted it, and the promise the caller
  /// waits on until the ask is written. A grant may consume it only after it
  /// was committed, through the exact pending N, in that order. Settling the
  /// promise never cancels the deadline: silence after a sent ask still
  /// expires the decision.
  @MainActor
  private final class ControlAsk {
    let request: String
    let display: String
    let picture: MirrorPictureGrantTag
    let deadline: ContinuousClock.Instant
    let focus: MirrorRouteFocus?
    let presentation: UUID
    let epoch: UInt64
    var timeout: Task<Void, Never>?
    var sent = false
    /// The exact pending generation N seen between the committed request R
    /// and any grant. Nil until that list arrives, in order.
    var pendingGeneration: String?
    private var continuation: CheckedContinuation<Void, Error>?
    private var outcome: Result<Void, Error>?

    init(
      request: String, display: String, picture: MirrorPictureGrantTag,
      deadline: ContinuousClock.Instant, focus: MirrorRouteFocus?, presentation: UUID,
      epoch: UInt64
    ) {
      self.request = request
      self.display = display
      self.picture = picture
      self.deadline = deadline
      self.focus = focus
      self.presentation = presentation
      self.epoch = epoch
    }

    func install(_ continuation: CheckedContinuation<Void, Error>) {
      if let outcome { continuation.resume(with: outcome) }
      else { self.continuation = continuation }
    }

    /// The ask was written: settle the caller's promise only. The deadline
    /// task stays alive until the ask leaves the slot.
    func resolve() { resume(.success(())) }

    func reject(_ error: Error) { resume(.failure(error)) }

    func cancelDeadline() {
      timeout?.cancel()
      timeout = nil
    }

    private func resume(_ result: Result<Void, Error>) {
      guard outcome == nil else { return }
      outcome = result
      continuation?.resume(with: result)
      continuation = nil
    }
  }

  /// One Stop in flight. It resolves only when the host has withdrawn the
  /// scope (or the link is gone); a committed Stop that the host keeps
  /// granting closes the exact link instead. It names the identities it is
  /// withdrawing from, so a replay of the original offer or a different live
  /// scope is never mistaken for a fresh withdrawal.
  @MainActor
  private final class ControlStop {
    let request: String?
    let scope: String?
    let display: String
    let picture: String?
    let pending: String?
    let granted: String?
    weak var focus: MirrorRouteFocus?
    var timeout: Task<Void, Never>?
    var committed = false
    var withdrawalConfirmed = false
    private var continuation: CheckedContinuation<Void, Error>?
    private var outcome: Result<Void, Error>?

    init(
      request: String?, scope: String?, display: String, picture: String?, pending: String?,
      granted: String?
    ) {
      self.request = request
      self.scope = scope
      self.display = display
      self.picture = picture
      self.pending = pending
      self.granted = granted
    }

    func install(_ continuation: CheckedContinuation<Void, Error>) {
      if let outcome { continuation.resume(with: outcome) }
      else { self.continuation = continuation }
    }

    func resolve() { settle(.success(())) }

    func reject(_ error: Error) { settle(.failure(error)) }

    private func settle(_ result: Result<Void, Error>) {
      guard outcome == nil else { return }
      outcome = result
      timeout?.cancel()
      timeout = nil
      continuation?.resume(with: result)
      continuation = nil
    }
  }

  private var admissionSource: (@MainActor () -> UInt64?)?
  private var controlAsk: ControlAsk?
  private var controlLease: MirrorControlLease?
  private var controlStop: ControlStop?
  /// Irreversible input revision. Every Stop, denial, pause, blur, detach,
  /// replacement or disconnect raises it; no lease or queued write from an
  /// older revision can commit.
  private var controlEpoch: UInt64 = 0
  /// Keyboard lifetime. Hiding the keyboard raises it before any write, so a
  /// late key callback from the old keyboard sends nothing. Balancing ups for
  /// keys whose down already went out are the one exemption.
  private var keyboardEpoch: UInt64 = 0
  private var controlFocus: MirrorRouteFocus?
  private var controlIsAppActive: (@MainActor () -> Bool)?
  private var controlKeyboard = false
  /// The focus reducer for this control lifetime, reachable only through the
  /// subscription of the exact connection epoch and mounted lease scope. It
  /// exists only with an armed lease and stays inert until the host negotiates
  /// focus metadata.
  private lazy var hostFocus = MirrorHostFocusGate(
    currentEpoch: { [weak self] in self?.connectEpoch })
  /// The input mode this presentation may use now: Direct Touch unless a
  /// Touchpad was selected while an armed full-display grant allowed it.
  /// Authority loss resets it, so a stale selection never outlives its grant.
  private(set) var inputMode: MirrorInputMode = .directTouch
  /// Mirror Spaces: the Mac's offer, the attachment's opaque ownership and
  /// the one admitted switch. Every authority loss clears it.
  private var spaces = MirrorSpacesState()
  /// The presentation whose responder owns the keyboard. A late callback
  /// from an older presentation can never change newer status.
  private var keyboardPresentation: UUID?
  /// One identity per visible offer and ask/decision cycle, shared with JS.
  private var controlRevision: String?
  private var controlRevisionBasis: ControlRevisionBasis?
  /// A withdrawal is starting or in flight: keep the old identity published
  /// no longer, but never mint a new one until it resolves.
  private var controlRevisionSuspended = false
  /// A bounded picture loss paused control instead of detaching it: the
  /// grant, the lease and its revision stay, while every new stroke, key and
  /// keyboard is refused. Only the exact owner/grant may lift it; a real
  /// background or a detached view retires control as before.
  private var controlPausedForPictureLoss = false
  /// Our own desktop switch is running: input is off while the lease and its
  /// attachment stay, so the Mac's pending and renewal are read as one
  /// suspended consent rather than a withdrawal.
  private var controlSuspendedForSwitch = false
  /// Bounds the wait for the Mac's renewal; cancelled by every end.
  private var switchTimeout: Task<Void, Never>?
  // JS keeps its applied mode across a bounded pause on the same revision.
  private var pausedTrackpadRevision: String?
  /// Key downs that actually reached the wire and still owe one up. A
  /// balancing up is allowed once, even after the keyboard lifetime retired.
  private struct HeldKey: Equatable {
    let controlEpoch: UInt64
    let scope: String
    let keyboardEpoch: UInt64?
    let modifiers: UInt32
  }

  private var owedKeyUps: [UInt32: HeldKey] = [:]
  private var spentControlIDs = Set<String>()
  private var lastCatalogGeneration: String?
  private weak var registrationFocus: MirrorRouteFocus?
  var canPresentControl: (@MainActor () -> Bool)?
  private final class PendingControlMove {
    let lease: MirrorControlLease
    var payload: Data
    var point: MirrorGeometry.Point

    init(lease: MirrorControlLease, payload: Data, point: MirrorGeometry.Point) {
      self.lease = lease
      self.payload = payload
      self.point = point
    }
  }
  private var pendingControlMove: PendingControlMove?
  /// Bounded control write chain: an unbounded queue of held keys is a leak.
  private var controlWritesPending = 0
  private static let maxPendingControlWrites = 32
  /// A committed string's writes, paced: each unit is one text run or one key
  /// tap (down then up), handed over whole, and only a few units are on the
  /// wire at once. Later text waits here instead of taking the queue's last
  /// places; a press, Stop, lease change, background, lock or keyboard close
  /// drops what is left. Units already handed over keep their order.
  private var pendingTextUnits: [[MirrorInput]] = []
  private var pendingTextLease: MirrorControlLease?
  private var pendingTextEpoch: UInt64?
  private var textUnitsInFlight = 0
  private var pumpingText = false
  private static let maxTextUnitsInFlight = 2
  /// Writes the pacer leaves free for keys, releases and control messages.
  private static let controlWriteReserve = 4
  /// The mode-change fence over the ordered input queue; reset per connection.
  private var inputFence = MirrorInputFence<PointerPress>()
  /// The last pointer fraction that reached the wire, for the fence's balancing up.
  private var lastPointerPoint: MirrorGeometry.Point?

  /// One held pointer button: the lease that pressed it and the up that balances it.
  private struct PointerPress: Equatable {
    let lease: MirrorControlLease
    let upAction: String
  }

  /// What a revision identifies: the offer or decision, the presentation that
  /// shows it and the route that owns it. A change retires the old revision.
  private struct ControlRevisionBasis: Equatable {
    var owner: Int
    var request: String
    var display: String
    var picture: String
    var presentation: UUID?
    var focusID: String?
  }

  /// Exactly-once completion for one queued control write, so the pending
  /// count is released whether it committed, was rejected or failed.
  private final class ControlWriteTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func once(_ body: () -> Void) {
      let run = lock.withLock { () -> Bool in
        guard !done else { return false }
        done = true
        return true
      }
      if run { body() }
    }
  }

  /// The ingress decoder is the only admission counter that can attest a
  /// frame the visible surface could actually present. Installed once by
  /// `MirrorLivePictureIngress`; without it control never arms.
  func installAdmissionSource(_ source: @escaping @MainActor () -> UInt64?) -> Bool {
    guard admissionSource == nil else { return false }
    admissionSource = source
    return true
  }

  /// True only while this connection holds the exact granted scope, the
  /// exact picture it was granted for, the same input revision, route focus
  /// and mounted presentation, and a frame admitted after the approval has
  /// been drawn by the visible surface.
  var controlInputArmed: Bool {
    guard !controlPausedForPictureLoss, !controlSuspendedForSwitch,
      controlLeaseCurrent, let lease = controlLease, focusStillActive(lease),
      isCurrent(owner: lease.picture.owner)
    else { return false }
    return true
  }

  /// The lease checks a write commit can make without reacquiring the route
  /// focus or admission locks the writer already holds. Focus and admission
  /// are still enforced by the outer `whileActive` around the write; this
  /// predicate never weakens them, it only stops relocking them.
  private var controlLeaseCurrent: Bool {
    guard !controlSuspendedForSwitch,
      let lease = controlLease, lease.armed, lease.epoch == controlEpoch, link != nil,
      let presentation = lease.presentation, presentation == viewCallbackOwner,
      presentation == picturePresentation, canPresentControl?() == true,
      runningPicture == lease.picture
    else { return false }
    if lease.singleWindow {
      // A window's picture scope is its input scope. Only the commit-safe
      // identity checks run here: the writer may already hold the focus lock.
      guard let list = windowList, windowGrantCurrent(lease, list: list) else { return false }
      return true
    }
    guard let offer = windowList.flatMap(MirrorControlWire.offer),
      offer.phase == .granted, offer.controlScope == lease.controlScope,
      offer.generation == lease.grantedGeneration, offer.request == lease.request,
      MirrorControlWire.agrees(
        offer, request: lease.request, display: lease.display, picture: lease.picture.scope)
    else { return false }
    return true
  }

  private func focusStillActive(_ lease: MirrorControlLease) -> Bool {
    if let id = lease.focusId { return controlFocus?.id == id && controlFocus?.isActive == true }
    return controlFocus == nil
  }

  /// The control state as the offer, the ask, the stop and the lease describe it.
  private var controlPhase: MirrorControlPhase {
    guard !closing, !controlRevisionSuspended, link != nil, controlStop == nil,
      eligibleControlFocus != nil else { return .unavailable }
    if let lease = controlLease {
      if lease.singleWindow {
        guard let list = windowList, windowGrantLive(lease, list: list) else { return .unavailable }
        return lease.armed && controlInputArmed ? .active : .waitingForFrame
      }
      return lease.armed && controlInputArmed ? .active : .waitingForFrame
    }
    if controlAsk != nil { return .pending }
    guard let list = windowList, let offer = MirrorControlWire.offer(list) else {
      return .unavailable
    }
    if offer.inputPaused || !offer.canControl { return .paused }
    guard MirrorControlWire.mayAsk(offer), !spentControlIDs.contains(offer.generation),
      let picture = runningPicture,
      picture.windowId == nil, pictureSequence != nil,
      viewCallbackOwner != nil, picturePresentation == viewCallbackOwner,
      canPresentControl?() == true, offer.picture == picture.scope
    else { return .unavailable }
    return .available
  }

  /// The Mac's hold, once no ask, grant or stop of this connection is unresolved.
  var controlHold: MirrorControlHold? {
    guard !closing, link != nil, controlAsk == nil, controlLease == nil, controlStop == nil,
      windowFocus == nil else { return nil }
    return windowList.flatMap(MirrorControlWire.hold)
  }

  /// The person used this device while another one has control. One-shot: it
  /// leaves no ask behind, so the Mac may move the picture before it offers,
  /// and the ordinary ask follows that offer. One list is answered once.
  func takeControl(
    owner: String, focus: MirrorRouteFocus, isAppActive: @escaping @MainActor () -> Bool
  ) throws {
    guard ownerToken == owner, focus === eligibleControlFocus else { throw MirrorModuleError.superseded }
    guard focus.isActive, isAppActive() else { throw MirrorModuleError.cancelled }
    guard pendingShare == nil, pendingRegrant == nil, let modes = windowList?.viewerModes,
      let display = modes.mirror?.display
    else { throw MirrorModuleError.notOffered }
    let generation = modes.generation
    let admitted: (MirrorSession) -> Bool = {
      $0.windowList?.viewerModes?.generation == generation
        && !$0.spentControlIDs.contains(generation) && $0.controlHold == .taken
    }
    guard admitted(self) else { throw MirrorModuleError.notOffered }
    let payload = try JSONEncoder().encode(
      MirrorViewerModeRequest.controlAsk(generation: generation, display: display))
    enqueueWrite(
      .viewerModeRequest, payload: payload, focus: focus, isAppActive: isAppActive,
      authorize: { session, committing in
        guard admitted(session) else { return false }
        if committing { session.spentControlIDs.insert(generation) }
        return true
      })
  }

  /// One ask for input on the running full display. The Mac decides; this
  /// promise only says the ask was written, and the fixed deadline still
  /// expires the decision after that. Sources carry the outcome.
  func requestControl(
    owner: String, focus: MirrorRouteFocus?, revision: String,
    isAppActive: @escaping @MainActor () -> Bool
  ) async throws {
    guard ownerToken == owner else { throw MirrorModuleError.superseded }
    // The revision is this presentation's ask identity: a stale UI action
    // may never start a different ask.
    guard let issuingFocus = focus, issuingFocus === eligibleControlFocus,
      issuingFocus.id == controlRevisionBasis?.focusID, revision == controlRevision
    else { throw MirrorModuleError.superseded }
    if let focus {
      guard focus.isActive, isAppActive() else { throw MirrorModuleError.cancelled }
      // Control is for the Mac this route was opened to, not merely any
      // connected Mac.
      guard case let .connected(macId, _) = connection, macId == focus.macId else {
        throw MirrorModuleError.superseded
      }
    }
    guard case .connected = connection, link != nil else { throw MirrorModuleError.notConnected }
    guard controlAsk == nil, controlLease == nil, controlStop == nil,
      pendingShare == nil, pendingRegrant == nil
    else { throw MirrorModuleError.notOffered }
    guard let presentation = viewCallbackOwner, picturePresentation == presentation,
      canPresentControl?() == true, admissionSource != nil, let list = windowList,
      let offer = MirrorControlWire.offer(list), MirrorControlWire.mayAsk(offer),
      let modes = list.viewerModes, let picture = runningPicture, picture.windowId == nil,
      !spentControlIDs.contains(offer.generation),
      pictureSequence != nil, offer.picture == picture.scope
    else { throw MirrorModuleError.notOffered }

    let payload = try JSONEncoder().encode(
      MirrorViewerModeRequest.controlAsk(generation: modes.generation, display: offer.display))
    let ask = ControlAsk(
      request: modes.generation, display: offer.display, picture: picture,
      deadline: offerNow() + .seconds(65), focus: focus,
      presentation: presentation, epoch: controlEpoch)
    controlAsk = ask
    controlFocus = focus
    controlIsAppActive = isAppActive
    ask.timeout = Task { @MainActor [weak self] in
      do { try await ContinuousClock().sleep(until: ask.deadline) } catch { return }
      self?.controlAskExpired(ask)
    }
    publishControlChange()

    let epoch = connectEpoch
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      ask.install(continuation)
      enqueueWrite(
        .viewerModeRequest, payload: payload, focus: focus, isAppActive: isAppActive,
        authorize: { session, committing in
          // The full offer is validated again at write commit, not only when
          // the ask was created.
          guard session.controlAsk === ask, !ask.sent,
            let committed = session.windowList.flatMap(MirrorControlWire.offer),
            committed.phase == .offered, MirrorControlWire.mayAsk(committed),
            committed.generation == ask.request,
            MirrorControlWire.targets(
              committed, display: ask.display, picture: ask.picture.scope),
            session.offerNow() < ask.deadline,
            ask.epoch == session.controlEpoch,
            ask.presentation == session.viewCallbackOwner,
            ask.presentation == session.picturePresentation, session.canPresentControl?() == true,
            !session.spentControlIDs.contains(ask.request)
          else { return false }
          if committing {
            session.spentControlIDs.insert(ask.request)
            ask.sent = true
            ask.resolve()
          }
          return true
        },
        onRejected: { session in
          // Settle this exact ask exactly once even if retirement already
          // cleared the slot: a stranded continuation is a leak, and a late
          // rejection must never touch a replacement.
          ask.reject(MirrorModuleError.notOffered)
          if session.controlAsk === ask {
            session.controlAsk = nil
            ask.cancelDeadline()
          }
          session.publishControlChange()
        },
        onFailure: { session in
          ask.reject(MirrorModuleError.timeout)
          if session.controlAsk === ask {
            session.controlAsk = nil
            ask.cancelDeadline()
          }
          if session.connectEpoch == epoch, session.controlEpoch == ask.epoch {
            session.closeControlLink()
          }
        })
    }
  }

  /// Stop or cancel. Input and the ask are retired synchronously, before any
  /// write; the promise settles only when the host's withdrawal is visible,
  /// and a committed Stop the host keeps granting closes this exact link.
  /// When the pending generation is unknown there is no safe cancellation to
  /// send: close the exact link instead of assuming the grant is gone.
  func stopControl(
    owner: String, focus: MirrorRouteFocus?, revision: String,
    isAppActive: @escaping @MainActor () -> Bool
  ) async throws {
    guard ownerToken == owner else { throw MirrorModuleError.superseded }
    if let focus {
      guard focus.isActive, isAppActive() else { throw MirrorModuleError.cancelled }
      guard case let .connected(macId, _) = connection, macId == focus.macId else {
        throw MirrorModuleError.superseded
      }
    }
    guard let issuingFocus = focus, issuingFocus === eligibleControlFocus,
      issuingFocus.id == controlRevisionBasis?.focusID, revision == controlRevision
    else { throw MirrorModuleError.superseded }
    let hadControl = controlAsk != nil || controlLease != nil
    let lease = controlLease
    let ask = controlAsk
    // Our own switch is a suspended consent: the Mac published only the
    // pending generation, with no scope, so Stop cancels it like a pending ask.
    let switchPending = controlSuspendedForSwitch ? spaces.switchPending : nil
    let display = lease?.display ?? ask?.display
    let request = lease?.request ?? ask?.request
    let scope = switchPending == nil ? lease?.controlScope : nil
    let picture = lease?.picture.scope ?? ask?.picture.scope
    // Only an identity the host actually published may be cancelled: the
    // grant A for a lease, the pending N for a committed ask or a switch.
    let knownGeneration = switchPending ?? lease?.grantedGeneration ?? ask?.pendingGeneration
    let askUnsent = ask?.sent == false
    let generation = windowList?.viewerModes?.generation
    guard hadControl else { return }
    if controlLease?.singleWindow == true {
      // A window picture has no kind 216 withdrawal: Stop ends the dedicated
      // link exactly as a disconnect does, and never regrants.
      retireControlForStop()
      controlRevisionSuspended = false
      publishControlChange()
      closeControlLink()
      return
    }
    retireControlForStop()
    // A cancel before the ask was written has nothing to withdraw: the
    // queued write now fails at commit and the link stays usable.
    if lease == nil, askUnsent {
      controlRevisionSuspended = false
      publishControlChange()
      return
    }
    // The host already withdrew the whole control offer: nothing to send
    // and nothing to wait for. A different live scope is not a withdrawal;
    // it falls through to the generation check, which closes if it cannot be
    // verified.
    guard let knownGeneration, generation == knownGeneration, let display else {
      closeControlLink()
      return
    }
    let stop = beginControlStop(
      request: request, scope: scope, display: display, picture: picture,
      pending: switchPending ?? lease?.pendingGeneration ?? ask?.pendingGeneration,
      granted: switchPending == nil ? lease?.grantedGeneration : nil,
      generation: knownGeneration, focus: focus, isAppActive: isAppActive)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      stop.install(continuation)
    }
    controlRevisionSuspended = false
    publishControlChange()
  }

  func setOnlyDisplay(
    owner: String, focus: MirrorRouteFocus, revision: String, enabled: Bool,
    isAppActive: @escaping @MainActor () -> Bool
  ) async throws {
    guard ownerToken == owner, focus === eligibleControlFocus, focus === controlFocus,
      revision == controlRevision, controlRevisionBasis?.focusID == focus.id
    else { throw MirrorModuleError.superseded }
    guard isAppActive(), controlPhase == .active, let lease = controlLease, onlyDisplay != nil
    else { throw MirrorModuleError.notOffered }
    struct Request: Encodable {
      let generation: String
      let mode = "mirror"
      let display: String
      let scope: String
      let onlyDisplay: Bool
    }
    let payload = try JSONEncoder().encode(Request(
      generation: lease.grantedGeneration, display: lease.display,
      scope: lease.controlScope, onlyDisplay: enabled))
    let ticket = ControlWriteTicket()
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      enqueueWrite(
        .viewerModeRequest, payload: payload, focus: focus, isAppActive: isAppActive,
        authorize: { session, committing in
          guard session.controlLease == lease, session.controlLeaseCurrent,
            !session.controlPausedForPictureLoss, session.controlRevision == revision,
            session.registrationFocus === focus, session.controlFocus === focus,
            session.onlyDisplay != nil
          else { return false }
          if committing {
            session.hostFocus.bridge?.forgetTap()
            ticket.once { continuation.resume() }
          }
          return true
        },
        onRejected: { _ in ticket.once { continuation.resume(throwing: MirrorModuleError.notOffered) } },
        onFailure: { _ in ticket.once { continuation.resume(throwing: MirrorModuleError.cancelled) } })
    }
  }

  /// Select one desktop of the shown display. The row already froze what it
  /// displayed; this rechecks ownership, revision, current desktop, the live
  /// whole-display lease and one-at-a-time before it writes the Mac's own
  /// kind 28. The answer is sent, stale or unavailable: sent is dispatch only,
  /// and a switch is only a later host offer. No queue, no retry.
  func selectSpace(
    owner: String, focus: MirrorRouteFocus?, ownership: String, revision: String, space: String
  ) throws -> String {
    guard ownerToken == owner else { throw MirrorModuleError.superseded }
    guard let issuingFocus = focus, issuingFocus === eligibleControlFocus,
      issuingFocus.isActive
    else { throw MirrorModuleError.cancelled }
    guard case let .connected(macId, _) = connection, macId == issuingFocus.macId else {
      throw MirrorModuleError.superseded
    }
    guard link != nil else { throw MirrorModuleError.notConnected }
    let request = MirrorSpaceRequest(ownership: ownership, revision: revision, space: space)
    let attached = controlPhase == .active
    let wholeDisplay = controlLease?.singleWindow == false
    let admission = spaces.begin(request, attached: attached, wholeDisplay: wholeDisplay)
    guard admission == .sent, let lease = controlLease,
      let payload = MirrorSpaceGesture(
        space: space, revision: revision, scopedWindowSwitch: lease.controlScope
      )?.payload()
    else { return admission.rawValue }
    let isAppActive: @MainActor () -> Bool = controlIsAppActive ?? { false }
    enqueueWrite(
      .trackpadGesture, payload: payload, focus: focus, isAppActive: isAppActive,
      authorize: { session, committing in
        guard session.controlLease == lease, session.controlLeaseCurrent else { return false }
        if committing {
          session.spaces.settle(request)
          session.spaces.expect(
            MirrorSpaceSwitch(
              request: lease.request, display: lease.display, picture: lease.picture.scope,
              scope: lease.controlScope, generation: lease.grantedGeneration, space: space,
              now: session.offerNow()))
          session.beginSwitchTimeout()
        }
        return true
      },
      onRejected: { session in session.spaces.settle(request) },
      onFailure: { session in
        session.spaces.settle(request)
        if session.controlEpoch == lease.epoch { session.closeControlLink() }
      })
    return admission.rawValue
  }

  /// Select the input mode for this exact owner, focus and revision. The
  /// revision guard is the same one the keyboard uses; a mode change never
  /// touches the lease or asks the Mac for anything. Touchpad resolves to
  /// Direct Touch unless an armed full-display grant allows it, and the
  /// returned snapshot is the effective truth, not the ask.
  func setInputMode(
    owner: String, focus: MirrorRouteFocus?, mode: String, revision: String
  ) throws -> [String: Any] {
    guard ownerToken == owner else { throw MirrorModuleError.superseded }
    guard let issuingFocus = focus, issuingFocus === eligibleControlFocus,
      issuingFocus.id == controlRevisionBasis?.focusID, revision == controlRevision
    else { throw MirrorModuleError.superseded }
    if let focus {
      guard focus.isActive else { throw MirrorModuleError.cancelled }
      guard case let .connected(macId, _) = connection, macId == focus.macId else {
        throw MirrorModuleError.superseded
      }
    }
    guard case .connected = connection, link != nil else { throw MirrorModuleError.notConnected }
    let requested = MirrorInputMode(wire: mode)
    let singleWindow = controlLease?.singleWindow == true
    pausedTrackpadRevision = nil
    let previous = inputMode
    inputMode = MirrorInputModeAvailability.effective(
      requested: requested, armed: controlInputArmed, singleWindow: singleWindow)
    if inputMode != previous {
      fenceInput()
      liveViewHost?.inputModeChanged()
    }
    return MirrorInputModeAvailability.snapshot(
      requested: requested, armed: controlInputArmed, singleWindow: singleWindow)
  }

  /// A mode change is a fence for the input queue: edges still queued from
  /// the old mode are dropped at their commit check, and a button that already
  /// reached the wire is released exactly once under the lease that pressed it.
  private func fenceInput() {
    pendingControlMove = nil
    dropPendingText()
    hostFocus.bridge?.forgetTap()
    let owed = inputFence.modeChanged()
    guard !owed.isEmpty else { return }
    // A suspended switch: the Mac released every held key and button when C
    // died, and a release under the suspended lease would be refused and
    // close the picture. Forget them without writing.
    if controlSuspendedForSwitch {
      owedKeyUps.removeAll()
      return
    }
    let at = lastPointerPoint ?? MirrorGeometry.Point(x: 0.5, y: 0.5)
    for release in owed {
      let lease = release.press.lease
      guard controlWritesPending < Self.maxPendingControlWrites,
        let payload = MirrorInput.pointer(
          action: release.press.upAction, x: at.x, y: at.y
        ).payload(scopedWindowSwitch: lease.controlScope)
      else {
        closeControlLink()
        return
      }
      let ticket = inputFence.releaseTicket(key: release.key, press: release.press)
      controlWritesPending += 1
      let writeTicket = ControlWriteTicket()
      let focus = controlFocus
      let isAppActive: @MainActor () -> Bool = controlIsAppActive ?? { false }
      var fenceRefused = false
      enqueueWrite(
        .input, payload: payload, focus: focus, isAppActive: isAppActive,
        balancesCommittedHold: true,
        authorize: { session, committing in
          guard session.inputFence.admits(ticket) else {
            fenceRefused = true
            return false
          }
          guard session.controlLease == lease,
            session.controlLeaseCurrent || session.controlPausedForPictureLoss
          else { return false }
          if committing {
            session.inputFence.delivered(ticket)
            writeTicket.once { session.controlWritesPending -= 1 }
          }
          return true
        },
        onRejected: { session in
          writeTicket.once { session.controlWritesPending -= 1 }
          if !fenceRefused, session.controlLease == lease { session.closeControlLink() }
        },
        onFailure: { session in
          writeTicket.once { session.controlWritesPending -= 1 }
          if session.controlEpoch == lease.epoch { session.closeControlLink() }
        })
    }
  }

  /// Show or hide the native keyboard for the exact mounted control view.
  /// Hiding is always safe and retires the keyboard generation first; showing
  /// requires an armed lease for this focus and a responder that actually
  /// took the keyboard, which is reported back instead of assumed.
  func setKeyboard(
    owner: String, focus: MirrorRouteFocus?, visible: Bool, revision: String,
    isAppActive: @escaping @MainActor () -> Bool
  ) throws {
    guard visible else {
      // Hiding the phone's own IME is local: a spent grant, focus or revision
      // must not leave the keyboard stuck.
      try dismissLocalKeyboard(owner: owner)
      return
    }
    guard ownerToken == owner, focus?.isActive != false, isAppActive()
    else { throw MirrorModuleError.notOffered }
    guard let issuingFocus = focus, issuingFocus === eligibleControlFocus,
      issuingFocus.id == controlRevisionBasis?.focusID, revision == controlRevision
    else { throw MirrorModuleError.superseded }
    if let focus {
      guard case let .connected(macId, _) = connection, macId == focus.macId else {
        throw MirrorModuleError.superseded
      }
    }
    guard controlInputArmed else { throw MirrorModuleError.keyboardUnavailable }
    if let focus, controlFocus !== focus { throw MirrorModuleError.superseded }
    guard setKeyboardVisible(true) else { throw MirrorModuleError.keyboardUnavailable }
    // Explicit Show clears a manual Hide. It cannot open on its own here:
    // the native path above already owns the keyboard action.
    hostFocus.bridge?.recordExplicitShow()
    publishControlChange()
  }

  /// Hide the phone's IME on request. Local: it needs no control lease, sends
  /// no input to the Mac, and is safe to repeat.
  func dismissLocalKeyboard(owner: String?) throws {
    // A Stop can close the link and leave no owner; only a newer one refuses.
    guard ownerToken == nil || ownerToken == owner else { throw MirrorModuleError.superseded }
    // Bind the manual Hide before the view drops the keyboard lifetime, so it
    // names the editor that was focused when the person hid it.
    hostFocus.bridge?.recordManualHide()
    // The mounted view retires its own keyboard lifetime while draining held
    // keys; without a view there is nothing to drain.
    if liveViewHost != nil {
      _ = setKeyboardVisible(false)
    } else {
      retireKeyboardGeneration()
    }
    publishControlChange()
  }

  /// The focus reducer's permission is the one `setKeyboard` enforces: an
  /// armed lease for this presentation and an active app, read live.
  private func focusKeyboardPermits() -> Bool {
    controlInputArmed && (controlIsAppActive?() ?? false)
  }

  /// Execute a reducer decision through the same keyboard path JavaScript
  /// uses. The reducer never touches the responder itself.
  private func performFocusDecision(_ decision: MirrorFocusDecision) {
    switch decision {
    case .showKeyboard:
      if setKeyboardVisible(true) {
        publishControlChange()
      } else {
        // The responder refused: the policy must not believe the keyboard is
        // up, or it would suppress the next real attempt.
        hostFocus.bridge?.recordBlur()
      }
    case .hideKeyboard:
      setKeyboardVisible(false)
      publishControlChange()
    case .none:
      break
    }
  }

  /// Mount the reducer for the lease that just armed. A lease replacement is
  /// an unmount followed by a mount, never an in-place adopt.
  private func mountFocusKeyboard(_ lease: MirrorControlLease) {
    guard let owner = ownerToken else { return }
    let bridge = MirrorFocusKeyboard(
      permits: { [weak self] in self?.focusKeyboardPermits() ?? false },
      perform: { [weak self] decision in
        guard let self else { return }
        self.performFocusDecision(decision)
      })
    bridge.mount(
      scope: MirrorFocusScope(
        session: owner, lease: "\(lease.controlScope):\(lease.grantedGeneration)"))
    // A mount replaces the previous bridge; a call queued for it keeps its old
    // subscription and is refused from here on.
    if let subscription = hostFocus.mount(bridge),
      !lease.singleWindow, windowList?.viewerModes?.mirror?.fieldTap == 1 {
      engageHostFocus(subscription)
    }
  }

  private func retireFocusKeyboard() {
    // The gate drops its reference before unmounting: executing the hide
    // decision must not reenter a reducer that is already unmounting.
    hostFocus.retire()
  }

  /// The exact subscription of the mounted focus bridge under a still-current
  /// lease, or nil. Reconnecting advances the epoch and retires old reports.
  func hostFocusSubscription() -> MirrorHostFocusSubscription? {
    guard controlInputArmed, let subscription = hostFocus.subscription,
      subscription.epoch == connectEpoch
    else { return nil }
    return subscription
  }

  /// One host focus report. The host capability is negotiated by the network
  /// lane that owns the wire format; until it calls `engageHostFocus`, this is
  /// inert. The message is `{scope, seq, generation, state}` and carries no
  /// field text. A report from a replaced connection is dropped by its
  /// subscription, never delivered to the replacement.
  func receiveHostFocus(_ subscription: MirrorHostFocusSubscription, message: [String: Any]) {
    hostFocus.receive(subscription, message)
  }

  /// The host advertised focus metadata for the control lifetime named by
  /// `subscription`. The call may be queued, so it revalidates the exact lease
  /// and connection at delivery: a prior lease's engage can never reach a
  /// replacement bridge.
  func engageHostFocus(_ subscription: MirrorHostFocusSubscription) {
    guard controlInputArmed else { return }
    hostFocus.engage(subscription)
  }

  /// The responder ended on its own (system dismissal or focus loss): the
  /// focus lifetime ends with it, unlike a programmatic hide that keeps a
  /// manual Hide.
  func keyboardResigned() {
    hostFocus.bridge?.recordBlur()
    keyboardEnded()
  }

  /// Send one HID key tap with its modifier bits under the exact control
  /// presentation. The guards are the keyboard's; nothing here asks the Mac
  /// for control or changes keyboard state, and the view re-checks its own
  /// lease before writing the pair.
  func sendKey(
    owner: String, focus: MirrorRouteFocus?, hidUsage: UInt32, modifiers: UInt32, revision: String,
    repeating: (() -> Bool)? = nil
  ) async throws {
    guard ownerToken == owner, focus?.isActive != false else {
      throw MirrorModuleError.notOffered
    }
    guard let issuingFocus = focus, issuingFocus === eligibleControlFocus,
      issuingFocus.id == controlRevisionBasis?.focusID, revision == controlRevision
    else { throw MirrorModuleError.superseded }
    if let focus {
      guard case let .connected(macId, _) = connection, macId == focus.macId else {
        throw MirrorModuleError.superseded
      }
    }
    guard MirrorHID.admitsKey(hidUsage, modifiers: modifiers)
    else { throw MirrorModuleError.notOffered }
    guard controlInputArmed, let host = liveViewHost else { throw MirrorModuleError.notOffered }
    guard let repeating else {
      guard host.tapHIDKey(hidUsage, modifiers: modifiers) else { throw MirrorModuleError.notOffered }
      return
    }
    guard repeating(), let lease = currentPointerLease(from: host, registration: viewCallbackOwner)
    else { throw MirrorModuleError.notOffered }
    let tap = RepeatingTap(current: repeating)
    for down in [true, false] {
      writeControl(.key(hidUsage: hidUsage, down: down, modifiers: modifiers),
        lease: lease, keyboardEpoch: keyboardEpoch, repeatTap: tap)
    }
    await wireTurn?.value
    guard tap.sent else { throw MirrorModuleError.notOffered }
  }

  /// Send one committed string (a clipboard paste) under the exact control
  /// presentation. The guards are the key row's, and the text is paced like
  /// the keyboard's committed text. Nothing here asks the Mac for control or
  /// changes keyboard state.
  func sendText(owner: String, focus: MirrorRouteFocus?, text: String, revision: String) async throws {
    guard ownerToken == owner, focus?.isActive != false else {
      throw MirrorModuleError.notOffered
    }
    guard let issuingFocus = focus, issuingFocus === eligibleControlFocus,
      issuingFocus.id == controlRevisionBasis?.focusID, revision == controlRevision
    else { throw MirrorModuleError.superseded }
    if let focus {
      guard case let .connected(macId, _) = connection, macId == focus.macId else {
        throw MirrorModuleError.superseded
      }
    }
    let events = MirrorCommittedText.events(text)
    guard !events.isEmpty else { return }
    guard controlInputArmed, let host = liveViewHost,
      let lease = currentPointerLease(from: host, registration: viewCallbackOwner)
    else { throw MirrorModuleError.notOffered }
    writeCommittedText(events, lease: lease, keyboardEpoch: keyboardEpoch)
  }

  private final class RepeatingTap {
    let current: () -> Bool
    var committed = false
    var sent = false
    init(current: @escaping () -> Bool) { self.current = current }
  }

  func currentPointerLease(from host: AppShareMirrorView, registration: UUID?) -> MirrorControlLease? {
    guard host === liveViewHost, let registration, registration == viewCallbackOwner,
          registration == picturePresentation else { return nil }
    guard let lease = controlLease, lease.epoch == controlEpoch, controlInputArmed
    else { return nil }
    return lease
  }

  func beginControlStroke(from host: AppShareMirrorView, registration: UUID?, hover: Bool = false) -> MirrorControlStroke? {
    guard let lease = currentPointerLease(from: host, registration: registration) else { return nil }
    if !hover { hostFocus.bridge?.forgetTap() }
    return MirrorControlStroke(
      lease: lease,
      write: { [weak self] event, tapRelease in
        self?.writeControl(event, lease: lease, keyboardEpoch: nil, tapRelease: tapRelease)
      },
      finish: {})
  }

  /// Capture the current lease for one keyboard action under the current
  /// keyboard lifetime. A key event queued before the keyboard was hidden
  /// fails at commit even if a new grant looks identical.
  func beginKeyboardStroke(from host: AppShareMirrorView, registration: UUID?) -> MirrorControlStroke? {
    guard host === liveViewHost, let registration, registration == viewCallbackOwner,
          registration == picturePresentation else { return nil }
    guard let lease = controlLease, lease.epoch == controlEpoch, controlInputArmed
    else { return nil }
    let keyboard = keyboardEpoch
    return MirrorControlStroke(
      lease: lease,
      write: { [weak self] event, _ in
        self?.writeControl(event, lease: lease, keyboardEpoch: keyboard)
      },
      writeText: { [weak self] events in
        self?.writeCommittedText(events, lease: lease, keyboardEpoch: keyboard)
      },
      finish: {})
  }

  /// Retire the current keyboard lifetime without touching the lease: the
  /// next keyboard gets a new generation and every queued key write from the
  /// old one fails at commit, except the one balancing up per committed down.
  /// Called synchronously before hiding.
  func retireKeyboardGeneration() {
    keyboardEpoch &+= 1
    controlKeyboard = false
    keyboardPresentation = nil
    dropPendingText()
  }

  /// The responder ended on its own (system dismissal or focus loss). Only the
  /// live presentation may report it, and it is published immediately.
  func keyboardEnded() {
    guard controlKeyboard || sources.controlKeyboard else { return }
    controlKeyboard = false
    keyboardPresentation = nil
    publishControlChange()
  }

  /// The mounted view went away. Only the registration that owned the ask,
  /// lease or keyboard may retire it; a superseded view leaves a newer
  /// presentation alone. When a release may still be owed, withdraw or close
  /// the exact link rather than forget the lease and leave the host holding
  /// keys.
  func controlViewDetached(_ registration: UUID?, layoutCheck: Bool = false) {
    guard let registration, registration == viewCallbackOwner else { return }
    // The first window grant precedes its pixels. A layout pass during that
    // gap is expected. Real detach, focus loss and scene exit always retire.
    if layoutCheck, let lease = controlLease, lease.singleWindow, !lease.armed,
       pendingShare?.grant == lease.picture, runningPicture == nil { return }
    picturePresentation = nil
    controlRevisionBasis = nil
    controlRevision = nil
    if controlAsk != nil || controlLease != nil || controlStop != nil || !owedKeyUps.isEmpty {
      closeControlLink()
    } else {
      publishControlChange()
    }
  }

  /// A short scene/notification/screenshot loss began for the exact owner.
  /// Control pauses instead of detaching: the grant, the lease and its
  /// revision stay, so the controlled share survives. The input queue of the
  /// moment before the loss is retired: a fence generation bump drops every
  /// queued pointer edge (a Direct Touch pair behind an outstanding write would
  /// otherwise commit after resume, because nothing else changed), and a
  /// button that already reached the wire is balanced exactly once. Key edges
  /// are mode-independent, so the fence never drops them; their lifetime is
  /// retired here instead, otherwise a hidden strip tap queued behind a write
  /// would commit after resume. An up that balances a committed down survives
  /// by its owed debt, exactly once. Publishing then makes the mounted view
  /// drop what it buffered through its normal `controlChanged` path. A repeat
  /// is a no-op and never extends the bound.
  func pauseControlForPictureLoss(owner: Int) {
    guard !controlPausedForPictureLoss else { return }
    guard isCurrent(owner: owner) else { return }
    audioSuspended = true
    audio?.suspend()
    guard controlLease != nil || controlAsk != nil || controlStop != nil || !owedKeyUps.isEmpty
    else { return }
    // A desktop switch already dropped the mode and remembers the choice.
    if inputMode == .touchpad { pausedTrackpadRevision = controlRevision }
    else if !controlSuspendedForSwitch { pausedTrackpadRevision = nil }
    controlPausedForPictureLoss = true
    retireKeyboardGeneration()
    fenceInput()
    publishControlChange()
  }

  /// The exact owner/grant is presented again. Input returns only when the
  /// lease still names that same picture and the mounted view can present it;
  /// otherwise the caller keeps the pause and nothing arms.
  @discardableResult
  func resumeControlAfterPictureLoss(owner: Int, grant: PictureGrant) -> Bool {
    if isCurrent(owner: owner), pictureForAdmittedOwner(owner) == grant {
      audioSuspended = false
    }
    guard controlPausedForPictureLoss else { return true }
    guard isCurrent(owner: owner), pictureForAdmittedOwner(owner) == grant,
      let lease = controlLease, lease.picture == grant,
      let presentation = viewCallbackOwner, picturePresentation == presentation,
      canPresentControl?() == true
    else { return false }
    controlPausedForPictureLoss = false
    publishControlChange()
    return true
  }

  /// The paused picture is gone or the bound ended it: drop the pause without
  /// giving input back. The next attach or ask starts a new lifetime.
  func endControlPictureLoss() {
    guard controlPausedForPictureLoss else { return }
    pausedTrackpadRevision = nil
    controlPausedForPictureLoss = false
    publishControlChange()
  }

  private func writeControl(
    _ event: MirrorInput, lease: MirrorControlLease, keyboardEpoch: UInt64?, tapRelease: Bool = false,
    repeatTap: RepeatingTap? = nil, paced: Bool = false, onSettled: ((Bool) -> Void)? = nil
  ) {
    // A pointer stroke carries no keyboard lifetime: it neither owns nor ends
    // the waiting string, so only an event with one can retire it.
    if !paced, pendingTextLease != nil,
      pendingTextLease != lease || (keyboardEpoch != nil && pendingTextEpoch != keyboardEpoch) {
      dropPendingText()
    }
    if !paced, pendingTextLease != nil {
      switch event {
      case .text:
        // A committed string is paced; a stray text event joins the same
        // queue so it can never jump it.
        pendingTextUnits.append([event])
        pumpPendingText()
        return
      case let .key(_, down, _) where down:
        // A repeat needs its down on the wire now to acknowledge it; behind
        // the string it would go out later while the caller already saw a
        // refusal. Refuse the repeat instead of queueing half of it.
        if repeatTap != nil { return }
        // A new press waits behind the committed string. Its release does
        // not: it balances a key already on the wire or is refused.
        pendingTextUnits.append([event])
        pumpPendingText()
        return
      case let .key(usage, false, _):
        // The matching down may still wait behind the string. The up joins
        // that same unit, never goes out first, and a drop removes both or
        // neither.
        if let index = pendingTextUnits.lastIndex(where: { unit in
          guard let last = unit.last, case let .key(queued, true, _) = last else { return false }
          return queued == usage
        }) {
          pendingTextUnits[index].append(event)
          pumpPendingText()
          return
        }
      case let .pointer(action, _, _) where action == "leftDown" || action == "rightDown":
        // A press takes the wire; what is left of the string is dropped.
        dropPendingText()
      default:
        break
      }
    }
    let settleTicket = ControlWriteTicket()
    var committed = false
    func settled() { settleTicket.once { onSettled?(committed) } }
    let key: (usage: UInt32, down: Bool, modifiers: UInt32)? = {
      if case let .key(hidUsage, down, modifiers) = event { return (hidUsage, down, modifiers) }
      return nil
    }()
    // An up that balances a down which actually reached the wire is sent even
    // after the keyboard lifetime retired: the host must never keep a key.
    let debt = key.map {
      HeldKey(controlEpoch: lease.epoch, scope: lease.controlScope,
              keyboardEpoch: keyboardEpoch, modifiers: $0.modifiers)
    }
    let balancing = key.map { !$0.down && owedKeyUps[$0.usage] == debt } ?? false
    let releasingPointer: Bool = {
      guard case let .pointer(action, _, _) = event else { return false }
      return action == "leftUp" || action == "rightUp"
    }()
    let pointer: (action: String, x: Double, y: Double)? = {
      if case let .pointer(action, x, y) = event { return (action, x, y) }
      return nil
    }()
    let press: PointerPress?
    let fenceKind: MirrorInputFence<PointerPress>.Kind
    switch pointer?.action {
    case "leftDown":
      press = PointerPress(lease: lease, upAction: "leftUp")
      fenceKind = .down
    case "rightDown":
      press = PointerPress(lease: lease, upAction: "rightUp")
      fenceKind = .down
    case "leftUp", "rightUp":
      press = PointerPress(lease: lease, upAction: pointer?.action ?? "")
      fenceKind = .up
    default:
      press = nil
      fenceKind = .other
    }
    // Only pointer and scroll edges depend on the input mode; a key or text
    // edge is the same event in both modes and must survive a mode switch.
    let modeDependent: Bool
    switch event {
    case .pointer, .scroll: modeDependent = true
    case .text, .key: modeDependent = false
    }
    let fenceTicket = inputFence.submit(
      kind: fenceKind, key: press?.upAction ?? "", press: press, modeDependent: modeDependent)
    var fenceRefused = false
    // A paused picture still lets the one balancing release out: the host must
    // never keep a key or a held pointer, but nothing new may start.
    let pausedBalance = controlPausedForPictureLoss && (balancing || releasingPointer)
    if tapRelease, controlLease == lease, !lease.singleWindow,
      windowList?.viewerModes?.mirror?.fieldTap == 1, let subscription = hostFocusSubscription() {
      engageHostFocus(subscription)
    }
    let fieldTap = tapRelease && pointer?.action == "leftUp" && !lease.singleWindow
      && windowList?.viewerModes?.mirror?.fieldTap == 1 && controlLease == lease && controlInputArmed
      ? hostFocus.bridge?.prepareTap() : nil
    guard controlLease == lease, pausedBalance || controlInputArmed, controlFocus != nil,
          balancing || (keyboardEpoch.map { $0 == self.keyboardEpoch } ?? true),
          let payload = event.payload(scopedWindowSwitch: lease.controlScope, fieldTap: fieldTap)
    else {
      // A down may still be queued behind another write, before it owes an up.
      // During a switch the Mac already released everything, so a refused
      // release from the old lease is not a picture loss.
      let currentRelease = key?.down == false && keyboardEpoch == self.keyboardEpoch
      // A paced up whose down never reached the wire balances nothing: its
      // skip is quiet, not a picture loss.
      let quietPacedRelease = paced && key?.down == false && !balancing
      if controlLease == lease && !controlSuspendedForSwitch && !quietPacedRelease
        && (currentRelease || balancing || releasingPointer) { closeControlLink() }
      settled()
      return
    }
    let move: PendingControlMove?
    if let pointer, pointer.action == "move" {
      let point = MirrorGeometry.Point(x: pointer.x, y: pointer.y)
      if let pendingControlMove, pendingControlMove.lease == lease {
        pendingControlMove.payload = payload
        pendingControlMove.point = point
        return
      }
      move = PendingControlMove(lease: lease, payload: payload, point: point)
    } else {
      // A click, scroll or key seals the preceding position in wire order.
      move = nil
    }
    pendingControlMove = move
    guard controlWritesPending < Self.maxPendingControlWrites else {
      settled()
      closeControlLink()
      return
    }
    controlWritesPending += 1
    let ticket = ControlWriteTicket()
    let focus = controlFocus
    let isAppActive: @MainActor () -> Bool = controlIsAppActive ?? { false }
    // The one write allowed past an inactive app is a release. The commit's
    // own held/owed checks still prove that its key or button reached the
    // wire; a release that does not balance anything is refused there.
    let balancesCommittedHold = (key?.down == false) || releasingPointer
    // A key write the queue retires (a retired keyboard lifetime, or an up
    // with nothing left to balance) never reached the wire: its commit refusal
    // is not a transport failure and must not close a healthy link.
    var retiredKey = false
    enqueueWrite(
      .input, payload: payload, focus: focus, isAppActive: isAppActive,
      balancesCommittedHold: balancesCommittedHold,
      move: move,
      onSent: { if key?.down == false { repeatTap?.sent = true } },
      authorize: { session, committing in
        if let repeatTap, let key, !(key.down ? repeatTap.current() : repeatTap.committed) {
          retiredKey = true
          return false
        }
        guard session.inputFence.admits(fenceTicket) else {
          fenceRefused = true
          return false
        }
        // Decide the balance here, not when the edge was queued: a tap's down
        // may still be ahead of its up, so owedKeyUps only holds it after the
        // down committed. Matching debt proves this exact down reached the
        // wire and still owes this up, so it is the one release a pause keeps.
        let balancesCommittedKey = key.map {
          !$0.down && session.owedKeyUps[$0.usage] == debt
        } ?? false
        guard session.controlLease == lease,
          session.controlLeaseCurrent
            || (session.controlPausedForPictureLoss
              && (balancesCommittedKey || releasingPointer))
        else { return false }
        if lease.singleWindow {
          guard session.windowList?.viewerModes?.singleWindow?.pictureScope == lease.controlScope
          else { return false }
        } else {
          guard session.windowList?.viewerModes?.mirror?.controlScope == lease.controlScope
          else { return false }
        }
        // Ordinary hide may balance a committed key once, on its original
        // live lease only. Focus, presentation and transport are still gated.
        if let key, !key.down {
          guard balancesCommittedKey else {
            retiredKey = true
            return false
          }
        } else if let keyboardEpoch, keyboardEpoch != session.keyboardEpoch {
          retiredKey = true
          return false
        }
        if committing {
          if key?.down == true { repeatTap?.committed = true }
          if let fieldTap { session.hostFocus.bridge?.commitTap(fieldTap) }
          if let key { session.owedKeyUps[key.usage] = key.down ? debt : nil }
          session.inputFence.delivered(fenceTicket)
          if let pointer {
            session.lastPointerPoint = move?.point ?? MirrorGeometry.Point(x: pointer.x, y: pointer.y)
          }
          committed = true
          ticket.once { session.controlWritesPending -= 1 }
          settled()
          session.wakeTextPacer()
        }
        return true
      },
      onRejected: { session in
        ticket.once { session.controlWritesPending -= 1 }
        settled()
        session.wakeTextPacer()
        if fenceRefused || retiredKey { return }
        let owed = key.map { !$0.down && session.owedKeyUps[$0.usage] == debt } ?? false
        if session.controlLease == lease && !session.controlSuspendedForSwitch
          && (owed || releasingPointer) { session.closeControlLink() }
      },
      onFailure: { session in
        ticket.once { session.controlWritesPending -= 1 }
        settled()
        session.wakeTextPacer()
        // The fence refused this edge as stale or already released: the link
        // is healthy, and the fence's own release balances any held press.
        if fenceRefused || retiredKey { return }
        if session.controlEpoch == lease.epoch { session.closeControlLink() }
      })
  }

  // MARK: - Paced committed text

  /// One committed string from the keyboard, queued behind anything already
  /// queued and paced onto the wire. A different lease or keyboard lifetime
  /// replaces what is left; pieces already handed over keep their order.
  func writeCommittedText(_ events: [MirrorInput], lease: MirrorControlLease, keyboardEpoch: UInt64?) {
    guard !events.isEmpty else { return }
    if pendingTextLease != lease || pendingTextEpoch != keyboardEpoch { dropPendingText() }
    pendingTextLease = lease
    pendingTextEpoch = keyboardEpoch
    pendingTextUnits.append(contentsOf: Self.textUnits(events))
    pumpPendingText()
  }

  /// One text run, or a key's down and up together: a unit reaches the wire
  /// whole, so a pressed key always has its release queued behind it.
  static func textUnits(_ events: [MirrorInput]) -> [[MirrorInput]] {
    var units: [[MirrorInput]] = []
    var index = 0
    while index < events.count {
      if case let .key(usage, true, _) = events[index], index + 1 < events.count,
        case let .key(released, false, _) = events[index + 1], released == usage {
        units.append([events[index], events[index + 1]])
        index += 2
      } else {
        units.append([events[index]])
        index += 1
      }
    }
    return units
  }

  /// Whether a refused write of this event leaves a hole a later piece would
  /// type after: a text run or a key press. A refused release is not one.
  private static func endsPasteOnRefusal(_ event: MirrorInput) -> Bool {
    switch event {
    case .text: return true
    case let .key(_, down, _): return down
    case .pointer, .scroll: return false
    }
  }

  /// Hands the next units over while a few are in flight and the queue keeps
  /// its reserve. Drops everything left once the lease, keyboard lifetime or
  /// armed input no longer holds.
  private func pumpPendingText() {
    guard !pumpingText else { return }
    pumpingText = true
    defer { pumpingText = false }
    while let lease = pendingTextLease, let epoch = pendingTextEpoch {
      // Cheap stored state only: this can run from a settle callback, and
      // the lease checks that take locks are for the write's own authorize.
      guard controlLease == lease, keyboardEpoch == epoch, link != nil else {
        dropPendingText()
        break
      }
      guard textUnitsInFlight < Self.maxTextUnitsInFlight,
        let unit = pendingTextUnits.first,
        controlWritesPending + unit.count <= Self.maxPendingControlWrites - Self.controlWriteReserve
      else { break }
      pendingTextUnits.removeFirst()
      textUnitsInFlight += 1
      var remaining = unit.count
      var lost = false
      for event in unit {
        writeControl(
          event, lease: lease, keyboardEpoch: epoch, paced: true,
          onSettled: { [weak self] committed in
            remaining -= 1
            if !committed, Self.endsPasteOnRefusal(event) { lost = true }
            guard remaining == 0, let self else { return }
            self.textUnitsInFlight -= 1
            // A refused piece can never be retried in order: keep the tail
            // only, never a gap in the middle. Only this lease's queue is
            // ended: a replacement lease's text is not this unit's to drop.
            if lost, self.pendingTextLease == lease { self.dropPendingText() }
            // Never pump inside the commit: it holds the admission lock the
            // armed-lease checks take. One main-actor turn later is still
            // ordered, because the queue is FIFO and the pump is idempotent.
            Task { @MainActor [weak self] in self?.pumpPendingText() }
          })
      }
    }
    if pendingTextUnits.isEmpty && textUnitsInFlight == 0 {
      pendingTextLease = nil
      pendingTextEpoch = nil
    }
  }

  /// Wakes the pacer one main-actor turn later, outside the write commit
  /// that holds the admission lock the armed-lease checks take.
  private func wakeTextPacer() {
    guard pendingTextLease != nil else { return }
    Task { @MainActor [weak self] in self?.pumpPendingText() }
  }

  /// Drops what is left of a committed string. Units already handed to the
  /// wire are not recalled; their releases stay in order behind them.
  private func dropPendingText() {
    pendingTextUnits.removeAll()
    pendingTextLease = nil
    pendingTextEpoch = nil
  }

  /// Arm the lease only for a frame admitted after the approval fence. A
  /// delayed pre-approval pixel, a cached rehost or an equal-size frame can
  /// never satisfy this, and the presentation must still be the nonnil
  /// registration that admitted the ask.
  private func armControl(if grant: PictureGrant, sequence: UInt64) {
    guard var lease = controlLease, !lease.armed, lease.epoch == controlEpoch,
      lease.picture == grant, admissionSource != nil, sequence >= lease.fence
    else { return }
    if lease.singleWindow {
      // The dedicated window binds at the first frame it can actually present:
      // its grant arrived with no mounted presentation to name.
      guard let presentation = viewCallbackOwner,
        lease.presentation == nil || lease.presentation == presentation,
        presentation == picturePresentation, canPresentControl?() == true,
        focusStillActive(lease), let list = windowList, windowGrantLive(lease, list: list)
      else { return }
      lease.presentation = presentation
      lease.armed = true
      controlLease = lease
      mountFocusKeyboard(lease)
      publishControlChange()
      return
    }
    guard let presentation = lease.presentation, presentation == viewCallbackOwner,
      presentation == picturePresentation, canPresentControl?() == true,
      focusStillActive(lease),
      let offer = windowList.flatMap(MirrorControlWire.offer),
      offer.phase == .granted, offer.controlScope == lease.controlScope,
      offer.generation == lease.grantedGeneration, offer.request == lease.request,
      MirrorControlWire.agrees(
        offer, request: lease.request, display: lease.display, picture: lease.picture.scope)
    else { return }
    lease.armed = true
    controlLease = lease
    // The renewed desktop is drawn: the row's switch mark is done.
    spaces.frameDrawn()
    mountFocusKeyboard(lease)
    publishControlChange()
  }

  private func applyControlHostState(owner: Int) {
    guard isCurrent(owner: owner) else { return }
    // A Stop that the host keeps granting is an unconfirmed withdrawal:
    // close the exact link rather than let the scope outlive the decision.
    if let stop = controlStop {
      guard let list = windowList, list.scopedWindow == true, list.isDesktopActive,
            list.windows.isEmpty, list.locked != true, list.offConsole != true,
            let modes = list.viewerModes, modes.active == "mirror", modes.offersMirror,
            modes.singleWindow == nil, modes.terminalConsent == nil,
            !modes.offered.contains("terminal"), let mirror = modes.mirror, mirror.valid,
            mirror.display == stop.display, mirror.pictureScope == stop.picture,
            mirror.automaticControl != true, MirrorMirrorGrant.isNonzeroUUID(modes.generation)
      else { closeControlLink(); return }
      let generation = modes.generation
      let retired = mirror.controlScope == nil &&
        (mirror.controlConsent == nil || mirror.controlConsent?.phase == .offered)
      let fresh = !spentControlIDs.contains(generation) && generation != stop.request
        && generation != stop.pending && generation != stop.granted && generation != stop.scope
        && generation != stop.display && generation != stop.picture
      if retired && fresh {
        controlStop = nil
        stop.withdrawalConfirmed = true
        controlRevisionSuspended = false
        owedKeyUps.removeAll()
        stop.resolve()
      } else {
        let identical = mirror.controlConsent?.request == stop.request &&
          ((generation == stop.pending && stop.granted == nil && mirror.controlConsent?.phase == .pending
            && mirror.controlScope == nil) ||
           (generation == stop.granted && mirror.controlConsent?.phase == .granted
            && mirror.controlScope == stop.scope))
        if stop.committed || !identical { closeControlLink() }
        return
      }
    }
    guard let list = windowList, let offer = MirrorControlWire.offer(list) else {
      if windowList?.viewerModes?.mirror?.controlScope != nil { closeControlLink() }
      else { retireControlState() }
      return
    }
    // Our own desktop switch: the Mac suspends the grant, then renews it with
    // a fresh scope. Only a switch this phone sent is read that way; a
    // changed scope or generation without one still ends control below.
    switch spaces.observeSwitch(spaceConsentFacts(offer), now: offerNow()) {
    case .switching:
      suspendControlForSwitch()
      return
    case let .renewed(scope, generation, pending):
      renewControlForSwitch(scope: scope, generation: generation, pending: pending, offer: offer)
      return
    case .ended:
      endControlSwitch()
      retireControlState()
      return
    case .none, .unchanged:
      break
    }
    if offer.phase == .offered && spentControlIDs.contains(offer.generation) &&
       !(controlAsk?.request == offer.generation && controlAsk?.pendingGeneration == nil) {
      closeControlLink()
      return
    }
    if offer.inputPaused || !offer.canControl {
      retireControlState()
      return
    }
    if let ask = controlAsk {
      switch offer.phase {
      case .pending:
        // Ordered: only after the ask was committed, and only the exact
        // pending list for this request, display and picture, with no scope.
        guard ask.sent, offer.request == ask.request, offer.controlScope == nil,
          MirrorControlWire.agrees(
            offer, request: ask.request, display: ask.display, picture: ask.picture.scope),
          MirrorMirrorGrant.isNonzeroUUID(offer.generation),
          offer.generation != ask.request, offer.generation != offer.display,
          offer.generation != offer.picture
        else {
          rejectControlAsk(.notOffered)
          closeControlLink()
          return
        }
        if let seen = ask.pendingGeneration {
          // Only an identical repeat is retained; a changed pending is a
          // conflicting answer.
          guard seen == offer.generation else {
            rejectControlAsk(.notOffered)
            closeControlLink()
            return
          }
        } else {
          guard spentControlIDs.insert(offer.generation).inserted else { closeControlLink(); return }
          ask.pendingGeneration = offer.generation
        }
      case .offered:
        // A repeat of the identical offered catalog is not a decision:
        // keep a committed ask waiting. Pending already advanced the
        // generation, so any offered list after it is a phase regression. A
        // fresh generation or a note is a denial and clears the ask.
        guard ask.pendingGeneration == nil, offer.generation == ask.request,
          MirrorControlWire.targets(
            offer, display: ask.display, picture: ask.picture.scope),
          list.viewerModes?.note == nil
        else {
          rejectControlAsk(.notOffered)
          return
        }
      case .granted:
        // The full ordered proof: committed R, exact pending N, then the
        // grant A carrying a fresh scope C, all distinct nonzero identities,
        // under the original deadline and the same epoch, focus and
        // presentation. The display must still be the one asked for.
        guard ask.sent, let pending = ask.pendingGeneration,
          offer.request == ask.request,
          let scope = offer.controlScope, MirrorMirrorGrant.isNonzeroUUID(scope),
          MirrorMirrorGrant.isNonzeroUUID(offer.generation),
          MirrorControlWire.agrees(
            offer, request: ask.request, display: ask.display, picture: ask.picture.scope),
          scope != ask.request, scope != pending, scope != offer.generation,
          scope != offer.display, scope != offer.picture,
          offer.generation != ask.request, offer.generation != pending,
          offer.generation != offer.display, offer.generation != offer.picture,
          offerNow() < ask.deadline, ask.epoch == controlEpoch,
          ask.presentation == viewCallbackOwner, ask.focus?.isActive != false,
          let fence = admissionSource?()
        else {
          rejectControlAsk(.notOffered)
          closeControlLink()
          return
        }
        guard spentControlIDs.insert(offer.generation).inserted,
              spentControlIDs.insert(scope).inserted else { closeControlLink(); return }
        controlAsk = nil
        ask.cancelDeadline()
        controlLease = MirrorControlLease(
          request: ask.request, display: ask.display, picture: ask.picture,
          controlScope: scope, pendingGeneration: pending,
          grantedGeneration: offer.generation, fence: fence, epoch: controlEpoch,
          focusId: ask.focus?.id, presentation: ask.presentation)
        controlFocus = ask.focus
        publishControlChange()
        return
      }
    }
    if let lease = controlLease {
      guard offer.phase == .granted, offer.controlScope == lease.controlScope,
        offer.generation == lease.grantedGeneration, offer.request == lease.request,
        MirrorControlWire.agrees(
          offer, request: lease.request, display: lease.display, picture: lease.picture.scope),
        lease.epoch == controlEpoch, lease.presentation == viewCallbackOwner,
        focusStillActive(lease)
      else {
        retireControlState()
        return
      }
      return
    }
    publishControlChange()
  }

  /// The consent fields a desktop switch reads, from the closed offer.
  private func spaceConsentFacts(_ offer: MirrorControlOffer) -> MirrorSpaceConsentFacts {
    let phase: MirrorSpaceConsentFacts.Phase
    switch offer.phase {
    case .offered: phase = .offered
    case .pending: phase = .pending
    case .granted: phase = .granted
    }
    return MirrorSpaceConsentFacts(
      phase: phase, request: offer.request, scope: offer.controlScope,
      generation: offer.generation, display: offer.display, picture: offer.picture)
  }

  /// The Mac started our switch: input goes off now, while the lease, its
  /// attachment, its revision and the offer stay. The keyboard lifetime is
  /// retired once, not once per pending repeat.
  private func suspendControlForSwitch() {
    guard !controlSuspendedForSwitch else { return }
    controlSuspendedForSwitch = true
    // Hold the chosen Touchpad across the suspension, like the picture-loss
    // pause: input is off now, but the same revision comes back armed.
    if inputMode == .touchpad { pausedTrackpadRevision = controlRevision }
    retireKeyboardGeneration()
    fenceInput()
    publishControlChange()
  }

  /// The Mac renewed our switch: the same request, display and picture under
  /// a fresh scope and generation. Rebuild the lease behind a fresh frame
  /// fence, so no tap lands before the new desktop is drawn.
  private func renewControlForSwitch(
    scope: String, generation: String, pending: String, offer: MirrorControlOffer
  ) {
    guard let lease = controlLease, !lease.singleWindow else {
      // The Mac already granted this scope; only closing the link ends it there.
      endControlSwitch()
      retireControlState()
      closeControlLink()
      return
    }
    guard let presentation = lease.presentation, presentation == viewCallbackOwner,
      presentation == picturePresentation, focusStillActive(lease),
      lease.epoch == controlEpoch, let fence = admissionSource?(),
      MirrorControlWire.agrees(
        offer, request: lease.request, display: lease.display, picture: lease.picture.scope),
      MirrorMirrorGrant.isNonzeroUUID(scope), MirrorMirrorGrant.isNonzeroUUID(generation),
      scope != lease.controlScope, scope != lease.request, scope != lease.display,
      scope != lease.picture.scope, scope != generation, scope != pending,
      generation != lease.request, generation != lease.display, generation != lease.picture.scope,
      generation != lease.grantedGeneration, generation != pending,
      pending != lease.request, pending != lease.display, pending != lease.picture.scope,
      !spentControlIDs.contains(scope), !spentControlIDs.contains(generation)
    else {
      endControlSwitch()
      retireControlState()
      closeControlLink()
      return
    }
    spentControlIDs.insert(scope)
    spentControlIDs.insert(generation)
    // The switch wait is over, but its row mark lasts until the new frame.
    switchTimeout?.cancel()
    switchTimeout = nil
    controlSuspendedForSwitch = false
    controlLease = MirrorControlLease(
      request: lease.request, display: lease.display, picture: lease.picture,
      controlScope: scope, pendingGeneration: pending, grantedGeneration: generation,
      fence: fence, epoch: controlEpoch, focusId: lease.focusId, presentation: presentation)
    publishControlChange()
  }

  /// Forget our switch wait and its bound. The lease is untouched.
  private func endControlSwitch() {
    switchTimeout?.cancel()
    switchTimeout = nil
    controlSuspendedForSwitch = false
    spaces.endSwitch()
  }

  /// Bound the renewal wait from the write that sent the switch: a Mac that
  /// never answers leaves control where it was, never input half on.
  private func beginSwitchTimeout() {
    switchTimeout?.cancel()
    switchTimeout = Task { @MainActor [weak self] in
      do { try await ContinuousClock().sleep(for: MirrorSpaceSwitch.wait) } catch { return }
      guard let self, self.spaces.switchWait != nil else { return }
      // A silent refusal leaves the same grant in the list: keeping it costs
      // nothing, while retiring it would drop control the Mac still shows.
      let offer = self.windowList.flatMap(MirrorControlWire.offer)
      let lease = self.controlLease
      let stillGranted = offer?.phase == .granted && lease != nil
        && offer?.controlScope == lease?.controlScope
        && offer?.generation == lease?.grantedGeneration
      switch self.spaces.expireSwitch(stillGranted: stillGranted) {
      case .forget:
        self.switchTimeout = nil
        self.controlSuspendedForSwitch = false
        self.publishControlChange()
      case .retire:
        self.endControlSwitch()
        self.closeControlLink()
      case .none:
        break
      }
    }
  }

  /// Reject the current ask exactly once and forget it.
  private func rejectControlAsk(_ error: MirrorModuleError) {
    guard let ask = controlAsk else { return }
    controlAsk = nil
    controlRevisionBasis = nil
    ask.cancelDeadline()
    ask.reject(error)
    publishControlChange()
  }

  private func controlAskExpired(_ ask: ControlAsk) {
    guard controlAsk === ask else { return }
    // The pending generation is the only identity the host published for
    // this ask; without it there is nothing safe to cancel.
    let generation = ask.pendingGeneration
    let isAppActive: @MainActor () -> Bool = controlIsAppActive ?? { false }
    controlAsk = nil
    ask.timeout = nil
    ask.reject(MirrorModuleError.timeout)
    retireControlForStop()
    guard ask.sent, let generation, windowList?.viewerModes?.generation == generation else {
      closeControlLink()
      return
    }
    beginControlStop(
      request: ask.request, scope: nil, display: ask.display, picture: ask.picture.scope,
      pending: generation, granted: nil, generation: generation,
      focus: ask.focus, isAppActive: isAppActive)
    publishControlChange()
  }

  /// Irreversible local retirement at Stop intent: bump the epoch first, then
  /// reject the ask and drop the lease. Every queued stroke or key write from
  /// the old epoch fails at commit, whatever the host does next; committed
  /// key downs still get their one balancing up.
  private func retireControlForStop() {
    controlEpoch &+= 1
    pendingControlMove = nil
    // The decision cycle is over even if an identical offer appears again:
    // hold the old identity until the withdrawal resolves, then mint a new
    // one. Never mint in the gap before the Stop is installed.
    controlRevisionSuspended = true
    controlRevisionBasis = nil
    controlRevision = nil
    if let ask = controlAsk {
      controlAsk = nil
      ask.cancelDeadline()
      ask.reject(MirrorModuleError.cancelled)
    }
    retireFocusKeyboard()
    let hadSurface = controlLease != nil || controlKeyboard
    owedKeyUps.removeAll()
    controlLease = nil
    controlFocus = nil
    controlIsAppActive = nil
    endControlSwitch()
    spaces.clear()
    if hadSurface {
      setKeyboardVisible(false)
      liveViewHost?.clearControlInput()
      onControlChanged?()
    }
    publishControlChange()
  }

  /// Queue one unmarked kind 216 withdrawal and wait for the host to show it.
  /// Resolves on a verified fresh list without the scope; a committed Stop
  /// still granted closes this exact link; a timeout closes it too.
  @discardableResult
  private func beginControlStop(
    request: String?, scope: String?, display: String, picture: String?,
    pending: String?, granted: String?, generation: String,
    focus: MirrorRouteFocus?, isAppActive: @escaping @MainActor () -> Bool
  ) -> ControlStop {
    let stop = ControlStop(
      request: request, scope: scope, display: display, picture: picture, pending: pending,
      granted: granted)
    stop.focus = focus
    controlStop = stop
    stop.timeout = Task { @MainActor [weak self] in
      do { try await ContinuousClock().sleep(for: .seconds(8)) } catch { return }
      guard let self, self.controlStop === stop else { return }
      self.controlStop = nil
      stop.reject(MirrorModuleError.timeout)
      self.closeControlLink()
    }
    guard let payload = try? JSONEncoder().encode(
      MirrorViewerModeRequest.controlStop(generation: generation, display: display))
    else {
      controlStop = nil
      stop.reject(MirrorModuleError.cancelled)
      return stop
    }
    let epoch = connectEpoch
    enqueueWrite(
      .viewerModeRequest, payload: payload, focus: focus, isAppActive: isAppActive,
      authorize: { session, committing in
        guard session.controlStop === stop,
          session.windowList?.viewerModes?.generation == generation
        else { return false }
        if committing { stop.committed = true }
        return true
      },
      onRejected: { session in
        if session.controlStop === stop { session.controlStop = nil }
        stop.reject(MirrorModuleError.cancelled)
        if !stop.withdrawalConfirmed, session.connectEpoch == epoch {
          session.closeControlLink()
        }
      },
      onFailure: { session in
        if session.controlStop === stop { session.controlStop = nil }
        stop.reject(MirrorModuleError.cancelled)
        if !stop.withdrawalConfirmed, session.connectEpoch == epoch {
          session.closeControlLink()
        }
      })
    return stop
  }

  private func retireControlState() {
    controlEpoch &+= 1
    pendingControlMove = nil
    controlRevisionSuspended = false
    controlPausedForPictureLoss = false
    controlRevisionBasis = nil
    if let ask = controlAsk {
      controlAsk = nil
      ask.cancelDeadline()
      ask.reject(MirrorModuleError.notOffered)
    }
    if let stop = controlStop {
      controlStop = nil
      stop.reject(MirrorModuleError.cancelled)
    }
    retireFocusKeyboard()
    let hadSurface = controlLease != nil || controlKeyboard
    owedKeyUps.removeAll()
    controlLease = nil
    controlFocus = nil
    controlIsAppActive = nil
    endControlSwitch()
    spaces.clear()
    if hadSurface {
      setKeyboardVisible(false)
      liveViewHost?.clearControlInput()
      onControlChanged?()
    }
    publishControlChange()
  }

  private func closeControlLink() {
    dropPendingText()
    // retireConnection clears the link and catalog before publishing teardown.
    _ = closeConnection(expectedEpoch: connectEpoch, reason: "refused", error: .notOffered)
  }

  /// Drive the mounted view's keyboard. Returns whether the requested state is
  /// actually held: a responder that refused acquisition reports false.
  @discardableResult
  private func setKeyboardVisible(_ visible: Bool) -> Bool {
    let held = liveViewHost?.setControlKeyboard(visible) ?? false
    controlKeyboard = visible && held
    keyboardPresentation = controlKeyboard ? viewCallbackOwner : nil
    return !visible || controlKeyboard
  }

  /// Mint, keep or retire the one revision JS uses for this presentation.
  /// Stable across duplicates and through active; new after any retirement or
  /// presentation change; never minted over an unresolved stop.
  private func refreshControlRevision() {
    // A withdrawal in flight keeps the identity of the decision it belongs
    // to, but no new offer may mint one until it resolves.
    if controlStop != nil || controlRevisionSuspended { return }
    let basis: ControlRevisionBasis?
    if let lease = controlLease {
      basis = ControlRevisionBasis(
        owner: connectEpoch, request: lease.request, display: lease.display,
        picture: lease.picture.scope, presentation: lease.presentation, focusID: lease.focusId)
    } else if let ask = controlAsk {
      basis = ControlRevisionBasis(
        owner: connectEpoch, request: ask.request, display: ask.display,
        picture: ask.picture.scope, presentation: ask.presentation, focusID: ask.focus?.id)
    } else if !closing, link != nil, let focus = eligibleControlFocus,
      let offer = windowList.flatMap(MirrorControlWire.offer), !spentControlIDs.contains(offer.generation),
      MirrorControlWire.mayAsk(offer), let picture = runningPicture, picture.windowId == nil,
      viewCallbackOwner != nil, canPresentControl?() == true,
      pictureSequence != nil, picturePresentation == viewCallbackOwner,
      offer.picture == picture.scope
    {
      basis = ControlRevisionBasis(
        owner: connectEpoch, request: offer.generation, display: offer.display,
        picture: offer.picture, presentation: viewCallbackOwner, focusID: focus.id)
    } else {
      basis = nil
    }
    guard let basis else {
      controlRevision = nil
      controlRevisionBasis = nil
      return
    }
    guard controlRevision == nil || basis != controlRevisionBasis else { return }
    controlRevision = UUID().uuidString.lowercased()
    controlRevisionBasis = basis
  }

  private func publishControlChange() {
    refreshInputMode()
    refreshControlRevision()
    refreshAudio()
    let phase = controlPhase
    let state = phase.sourceState
    syncSpaces(control: phase)
    let confirmedOnlyDisplay = state == "active" ? onlyDisplay : nil
    let keyboard = state == "active" && controlKeyboard
      && keyboardPresentation == viewCallbackOwner
    guard sources.controlState != state || sources.controlKeyboard != keyboard
      || sources.mirrorAudio != audio?.snapshot
      || sources.controlRevision != controlRevision || sources.onlyDisplay != confirmedOnlyDisplay
      || sources.controlHold != controlHold?.rawValue
      || sources.spaces != spaces.offer || sources.canSelectSpaces != spaces.canSelect
      || sources.spacesOwnership != spaces.ownership || sources.switchingSpace != spaces.switchingSpace
    else { return }
    var next = sources
    next.controlState = state
    next.controlHold = controlHold?.rawValue
    next.controlKeyboard = keyboard
    next.controlRevision = controlRevision
    next.onlyDisplay = confirmedOnlyDisplay
    next.mirrorAudio = audio?.snapshot
    next.spaces = spaces.offer
    next.canSelectSpaces = spaces.canSelect
    next.spacesOwnership = spaces.ownership
    next.switchingSpace = spaces.switchingSpace
    sources = next
    onControlChanged?()
  }

  /// The mode never outlives the authority that allowed it. One choke point:
  /// every grant, revoke, pause, replacement or detach publishes here.
  private func refreshInputMode() {
    let singleWindow = controlLease?.singleWindow == true
    // A paused picture or a suspended switch keeps the chosen Touchpad on the
    // same revision: it drops while input is off and comes back when the very
    // same lease arms again, instead of silently staying Direct Touch.
    let restoreTrackpad = pausedTrackpadRevision != nil && pausedTrackpadRevision == controlRevision
    let next = MirrorInputModeAvailability.effective(
      requested: restoreTrackpad ? .touchpad : inputMode,
      armed: controlInputArmed, singleWindow: singleWindow)
    // Keep the memory only while that revision may still come back: once it
    // is armed again the choice has been applied, and a lost lease drops it.
    if controlLease == nil || (controlInputArmed && next == .touchpad && !controlPausedForPictureLoss) {
      pausedTrackpadRevision = nil
    }
    guard next != inputMode else { return }
    inputMode = next
    liveViewHost?.inputModeChanged()
  }

  // MARK: - Quality changes (kind 17)

  /// One row's change: `value` is an exact choice the Mac offered, or nil for
  /// Auto. One change at a time, confirmed by the Mac's own kind 16 answer,
  /// never by a local guess.
  func changeQualityField(_ field: MirrorQualityField, value: Double?) async throws
    -> MirrorQualityAnswer
  {
    guard case .connected = connection, link != nil, ownerToken != nil else {
      throw MirrorModuleError.notConnected
    }
    guard let state = hostSettings else { throw MirrorModuleError.notConnected }
    guard settingsWaiter == nil else { throw MirrorModuleError.busy }
    let away = state.away?.thisConnectionAway == true
    let choices = field.choices(of: state)
    let exact: Double?
    if let value {
      // Never send a value the Mac does not offer: its choices are the gate,
      // not just the UI's.
      guard let checked = field.exact(value), choices.contains(checked) else {
        throw MirrorModuleError.notOffered
      }
      exact = checked
    } else {
      exact = nil
    }
    let pin = qualityPins[field]
    let current = field.read(state)
    let target: Double?
    if let exact {
      // A no-op is not ownership: selecting the running value records
      // nothing, so Auto has nothing of its own to undo.
      if current == exact {
        if let pin, pin.value != exact || pin.away != away { qualityPins[field] = nil }
        target = nil
      } else {
        target = exact
      }
    } else if let pin {
      // The Mac's value or domain moved on, or there is nothing safe to
      // restore: drop the pin and leave the Mac's own choice alone.
      if current != pin.value || away != pin.away {
        qualityPins[field] = nil
        target = nil
      } else if pin.restore == nil || pin.restore == pin.value
        || !(pin.restore.map(choices.contains) ?? false)
      {
        qualityPins[field] = nil
        target = nil
      } else {
        target = pin.restore
      }
    } else {
      target = nil
    }
    guard let target else {
      return MirrorQualityAnswer(field: field, requested: exact, applied: true, settings: state)
    }
    settingsToken += 1
    let token = settingsToken
    guard let payload = mirrorSettingsChange(token: token, change: field.change(to: target))
    else { throw MirrorModuleError.notOffered }
    let deadline = ContinuousClock.now + Self.settingsDeadline
    return try await withCheckedThrowingContinuation { continuation in
      let timeout = Task { @MainActor [weak self] in
        do { try await ContinuousClock().sleep(until: deadline) } catch { return }
        guard let self, let waiter = self.settingsWaiter, waiter.token == token else { return }
        self.settingsWaiter = nil
        waiter.finish(.failure(MirrorModuleError.timeout))
        if let settings = self.hostSettings { self.onHostSettings?(settings) }
      }
      let waiter = SettingsWaiter(
        token: token, field: field, target: target, automatic: exact == nil,
        restore: exact == nil ? nil : current, away: away, timeout: timeout,
        continuation: continuation)
      settingsWaiter = waiter
      enqueueWrite(
        .changeSettings, payload: payload,
        authorize: { session, _ in
          guard session.settingsWaiter === waiter, session.link != nil,
            ContinuousClock.now < deadline
          else { return false }
          // Auto writes only while the exact pin, host value and domain it
          // was queued under still hold: a kind 16 that moved any of them
          // retired the pin first, and the old restore would overwrite the
          // Mac's newer choice. This runs again at commit, just before the
          // bytes; after that there is no compare-and-set to rely on.
          if exact == nil {
            let now = session.hostSettings
            let nowAway = now?.away?.thisConnectionAway == true
            guard let now, session.qualityPins[field] == pin,
              field.read(now) == current, nowAway == away
            else {
              session.rejectSettingsWaiter(waiter, error: .cancelled)
              return false
            }
          }
          return true
        },
        onRejected: { session in
          guard session.settingsWaiter === waiter else { return }
          session.rejectSettingsWaiter(
            waiter, error: ContinuousClock.now >= deadline ? .timeout : .notConnected)
        },
        onFailure: { session in session.rejectSettingsWaiter(waiter, error: .notConnected) })
      // Shows the pending value; the answer's own kind 16 replaces it.
      onHostSettings?(state)
    }
  }

  /// The bitrate row's change; see `changeQualityField`.
  func changeQuality(_ bitrate: Int?) async throws -> MirrorQualityAnswer {
    try await changeQualityField(.bitrate, value: bitrate.map { Double($0) })
  }

  /// Settles one waiting change with a failure, exactly once.
  private func rejectSettingsWaiter(_ waiter: SettingsWaiter, error: MirrorModuleError) {
    guard settingsWaiter === waiter else { return }
    settingsWaiter = nil
    waiter.timeout.cancel()
    waiter.finish(.failure(error))
  }

  // Input remains disabled until the authenticated control and surface scopes are wired.
  func sendInput(_ payload: Data?) {}
}

enum MirrorModuleError: Error, Equatable {
  case notConnected
  case pairingRequired
  case macOffline
  case homeRouteUnavailable
  case homeRouteAmbiguous
  case homeIdentityUnavailable
  case homePinMismatch
  case homeProtocolMismatch
  case connectionFailed
  case appBackgrounded
  case moduleInactive
  case moduleReplaced
  case moduleDestroyed
  case notOffered
  /// A refusal the Mac explained in its own words; the message is that note.
  case notOfferedNote(String)
  /// The mounted view refused the keyboard show: no armed lease or no responder.
  case keyboardUnavailable
  case offerExpired
  case noPicture
  case superseded
  case cancelled
  case timeout
  case busy

  static func connectFailure(_ error: Error) -> MirrorModuleError {
    if let failure = error as? MirrorModuleError { return failure }
    if error is CancellationError { return .cancelled }
    switch error as? MirrorLiveTransportError {
    case .timeout: return .timeout
    case .unauthorized: return .homeRouteUnavailable
    default: return .connectionFailed
    }
  }

  var connectionReason: String {
    switch self {
    case .appBackgrounded, .moduleInactive, .moduleReplaced, .moduleDestroyed, .cancelled, .timeout:
      return code
    case .connectionFailed, .macOffline:
      return "networkLost"
    default:
      return "refused"
    }
  }

  var code: String {
    switch self {
    case .notConnected: return "notConnected"
    case .pairingRequired: return "pairingRequired"
    case .macOffline: return "macOffline"
    case .homeRouteUnavailable: return "homeRouteUnavailable"
    case .homeRouteAmbiguous: return "homeRouteAmbiguous"
    case .homeIdentityUnavailable: return "homeIdentityUnavailable"
    case .homePinMismatch: return "homePinMismatch"
    case .homeProtocolMismatch: return "homeProtocolMismatch"
    case .connectionFailed: return "connectionFailed"
    case .appBackgrounded: return "appBackgrounded"
    case .moduleInactive: return "moduleInactive"
    case .moduleReplaced: return "moduleReplaced"
    case .moduleDestroyed: return "moduleDestroyed"
    case .notOffered: return "notOffered"
    case .notOfferedNote: return "notOfferedNote"
    case .keyboardUnavailable: return "keyboardUnavailable"
    case .offerExpired: return "offerExpired"
    case .noPicture: return "noPicture"
    case .superseded: return "superseded"
    case .cancelled: return "cancelled"
    case .timeout: return "timeout"
    case .busy: return "busy"
    }
  }

  var message: String {
    switch self {
    case .notConnected: return "Not connected to this Mac."
    case .pairingRequired: return "Pair with this Mac first."
    case .macOffline: return "This Mac is offline."
    case .homeRouteUnavailable: return "This saved Mac isn’t available on your local network."
    case .homeRouteAmbiguous: return "More than one local route was found for this Mac."
    case .homeIdentityUnavailable: return "This device’s pairing identity is unavailable."
    case .homePinMismatch: return "The Mac’s identity does not match the saved pairing."
    case .homeProtocolMismatch: return "The Mac did not negotiate the expected AppShare protocol."
    case .connectionFailed: return "The connection to this Mac failed."
    case .appBackgrounded: return "Mirror closes when the app goes to the background."
    case .moduleInactive: return "Mirror is unavailable in this app session."
    case .moduleReplaced: return "Mirror restarted in the app."
    case .moduleDestroyed: return "This app session ended."
    case .notOffered: return "This Mac is not offering that."
    case let .notOfferedNote(note): return note
    case .keyboardUnavailable: return "The keyboard did not open."
    case .offerExpired: return "That list is no longer live."
    case .noPicture: return "There is no picture to zoom."
    case .superseded: return "A newer connect took its place."
    case .cancelled: return "Cancelled."
    case .timeout: return "The Mac did not answer in time."
    case .busy: return "Another change is waiting for the Mac."
    }
  }
}

/// Decodes one window picture off the main actor. The caller already bounded
/// the bytes and named the kind by its magic; ImageIO checks the exact size
/// before any bitmap is made, and caching stays off so nothing reaches a
/// shared image cache. An icon is exactly 96 by 96; a still fits the 208 by
/// 132 thumbnail box with a single frame.
func decodesWindowArtwork(_ image: Data, kind: String) -> Bool {
  guard kind == "icon" || kind == "still",
    let source = CGImageSourceCreateWithData(image as CFData, nil),
    CGImageSourceGetCount(source) == 1,
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
    let width = properties[kCGImagePropertyPixelWidth] as? Int,
    let height = properties[kCGImagePropertyPixelHeight] as? Int
  else { return false }
  if kind == "still" {
    guard (1...MirrorWindowArtworkStore.stillMaxWidth).contains(width),
      (1...MirrorWindowArtworkStore.stillMaxHeight).contains(height)
    else { return false }
  } else {
    guard width == 96, height == 96 else { return false }
  }
  // The image is lazy: only reading its pixels proves the body is whole.
  return CGImageSourceCreateImageAtIndex(
    source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)?.dataProvider?.data != nil
}
