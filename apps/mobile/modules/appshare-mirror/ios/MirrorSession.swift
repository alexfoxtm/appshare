import Foundation

/// The module's session: one connection at a time (§4). Owns the connection
/// and share state machines, the transport and decoder seams, and the kind 9
/// sender. The view owns the zoom state and reports pane changes here; this
/// is the only place a kind 9 goes out, and only on a pane, frame-rate or
/// pointer-flag change — never from a zoom, pinch or pan (§6).
///
/// Main-actor confined: every state touch and every observer call runs on
/// the main thread, so `onShareEnded` reaches the view there. Share start
/// and stop transport writes share one ordered stream (`wireTurn`), and each
/// `connect` does all of its transport work as one turn on the ordered
/// connect stream (`transportTurn`): a turn starts only after the turn
/// before it has completely finished, so at most one `open` is ever in
/// flight, and a turn whose `open` succeeded after it lost the epoch closes
/// the transport before the turn ends.
@MainActor
final class MirrorSession {
  enum Connection: Equatable {
    case idle
    case connecting(macId: String)
    case connected(macId: String, macName: String, route: String)
    case reconnecting(macId: String, attempt: Int)
    case closed(macId: String, reason: String, message: String?, willRetry: Bool)
  }

  enum Share: Equatable {
    case none
    case starting(target: String)
    case sharingScreen(picture: MirrorGeometry.Size)
    case sharingWindow(app: String, title: String, picture: MirrorGeometry.Size)
    case switching
    case ended(reason: String)
  }

  struct Sources: Equatable {
    var screenOffered = false
    var displayId: String?
    var displays: [MirrorMirrorGrant.Display] = []
    var canControl = false
    var inputPaused = false
    var windowOffered = false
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
  var onFirstFrame: ((Int, MirrorGeometry.Size, AppShareMirrorView.ShareTarget) -> Void)?
  var onPictureSizeChanged: ((Int, MirrorGeometry.Size) -> Void)?
  var onShareEnded: (() -> Void)?

  /// Captures a held pointer's release, if any, as a wire payload. The view
  /// sets this in `attach` (and clears it in `detach`); `connect` captures
  /// it together with the epoch bump, before any suspension, so an
  /// overlapping replacement cannot miss it.
  var onCapturePointerRelease: (() -> Data?)?

  /// The first frame of the live share, kept so a view that mounts onto a
  /// running share gets both events with no new frame needed (§4.4).
  var lastFrame: (id: Int, size: MirrorGeometry.Size, target: AppShareMirrorView.ShareTarget)?

  var transport: MirrorTransport?
  let decoder: MirrorFrameDecoder

  private var connectEpoch = 0
  /// The epoch whose `connect` published `connected`. Zero before the first one.
  private var connectedEpoch = 0
  private var shareGeneration = 0
  private var frameId = 0
  /// Serializes waiter completion and invalidation (§4.3). Every take,
  /// install and clear of the pending share happens under this lock, so a
  /// frame, a stop and a replacement cannot interleave.
  private let shareLock = NSLock()
  /// The share request waiting on its first drawn frame (§4.3).
  private var pendingShare: CheckedContinuation<Void, Error>?
  private var pendingShareGeneration = 0
  private var pane = MirrorGeometry.Size.zero
  private var localCursor = true
  private var fps = 60
  /// The last kind 2 this connection sent, cleared with the epoch that
  /// owned it. The share requests read its viewer-mode generation, display
  /// offer and input grant.
  private var windowList: MirrorWindowList?
  /// The one-shot viewer-mode generation a request already used. The host
  /// rotates the generation after every begin or reject; a repeated request
  /// with the old one is refused here before it reaches the Mac.
  private var reservedGeneration: String?
  /// The viewer-mode generation and share generation of the pending
  /// first-frame request, so a rejection or timeout settles it and never a
  /// replacement.
  private var pendingRequestGeneration: String?
  private var pendingRequestShareGeneration: Int?
  private var pendingTimeout: Task<Void, Never>?

  /// Ordered stream of share start and stop transport writes. Each position
  /// is reserved synchronously at admission (`openShare`) or invalidation
  /// (`stopSharing`): the write in a position waits for the earlier
  /// transport write to finish before starting its own. Waiter cancellation
  /// stays immediate and never waits on a write.
  private var wireTurn: Task<Void, Never>?

  /// The tail of the ordered connect stream: the most recently reserved
  /// connect turn. Each `connect` does all of its transport work as one
  /// turn, and a turn starts only after the turn before it has completely
  /// finished, so at most one `open` is ever in flight. Waiting for the
  /// previous turn already includes waiting for its release write.
  private var transportTurn: Task<Void, Never>?

  init(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) {
    self.decoder = decoder
  }

  // MARK: - Connection (§4.2)

  private func requireTransport() throws -> MirrorTransport {
    // A missing transport is a failure: nothing may report a Mac connected
    // without the transport confirming it.
    guard let transport else { throw MirrorModuleError.notConnected }
    return transport
  }

  /// Reserve the next position on the ordered connect stream and run `work`
  /// after the previous turn completely finished. Synchronous: call in the
  /// entry critical section so positions follow epoch order. The body never
  /// runs inline: it is queued on the main queue and starts after the caller
  /// reaches its await. The tail stores a plain task that awaits the outcome
  /// task, so the stream type stays fixed while `connect` awaits its own
  /// turn's `Result`.
  private func enqueueTransportTurn<R>(_ work: @escaping () async -> R) -> Task<R, Never> {
    let gate = transportTurn
    let turn = Task<R, Never> { @MainActor in
      await gate?.value
      return await work()
    }
    transportTurn = Task { @MainActor in
      _ = await turn.value
    }
    return turn
  }

  func connect(macId: String, macName: String) async throws -> [String: String] {
    let transport = try requireTransport()
    // Reserve the epoch and retire the share together, before any
    // suspension, capturing the view's held release at that point and
    // reserving this connect's turn on the ordered stream. An overlapping
    // second connect then sees the consumed press and the newer epoch and
    // queues behind this turn instead of opening immediately.
    let (_, displaced, hadShare, turn) = openEpoch(macId: macId, macName: macName, transport: transport)
    // The old Mac's sources are gone with its epoch; publish the empty set
    // before this connect can suspend.
    sources = Sources()
    displaced?.resume(throwing: MirrorModuleError.cancelled)
    // The retire cleared the share; now clear the mounted view. The press is
    // already consumed above, so this sends no second release.
    if hadShare {
      onShareEnded?()
    }
    // The one await in `connect`: its own turn's outcome. Nothing else.
    // A cancelled caller continues waiting for the session-owned turn's
    // outcome; the turn lives in the session so the stream never stalls.
    switch await turn.value {
    case let .success(result):
      return result
    case let .failure(error):
      throw error
    }
  }

  /// Connect entry: bump the epoch, retire the share, capture the held
  /// release and publish `connecting`, then reserve this connect's turn on
  /// the ordered stream — all under the lock and before any suspension, so
  /// the order of turns is the order of epochs. A second connect ends the
  /// current share in the same critical section as the epoch bump, and takes
  /// the release with it, so an overlapping replacement cannot miss it.
  private func openEpoch(
    macId: String, macName: String, transport: MirrorTransport
  ) -> (
    epoch: Int, displaced: CheckedContinuation<Void, Error>?,
    hadShare: Bool, turn: Task<Result<[String: String], MirrorModuleError>, Never>
  ) {
    shareLock.lock()
    defer { shareLock.unlock() }
    connectEpoch += 1
    // The cached list and its one-shot generation belonged to the epoch
    // that just ended. A new Mac must never inherit the previous offer.
    windowList = nil
    reservedGeneration = nil
    let hadShare: Bool = {
      if pendingShare != nil { return true }
      if case .none = share { return false }
      return true
    }()
    let displaced = retireShareLocked()
    let release = onCapturePointerRelease?()
    connection = .connecting(macId: macId)
    let epoch = connectEpoch
    let turn = enqueueTransportTurn {
      await self.runConnectTurn(epoch: epoch, macId: macId, macName: macName, release: release, transport: transport)
    }
    return (epoch, displaced, hadShare, turn)
  }

  /// One connect's transport work on the ordered stream. Steps, in order:
  /// T0 wait for the previous turn (done by the stream wrapper, which also
  /// covered its release write and cleanup close); T1 send the captured
  /// release even if already superseded; T2 recheck ownership, else
  /// `superseded` with no open and no close; T3 `open`; T4 on throw
  /// `failOpen` and the mapped error, no close; T5 `publishConnected`; T6 on
  /// loss `close` inside the turn, then `superseded`. Returns its outcome
  /// and never throws it.
  private func runConnectTurn(
    epoch: Int, macId: String, macName: String, release: Data?, transport: MirrorTransport
  ) async -> Result<[String: String], MirrorModuleError> {
    // T1: the press was on the old Mac and that Mac must get its `leftUp`,
    // even if this connect already lost the epoch.
    if let release {
      await sendRelease(release)
    }
    // T2: recheck ownership under the lock. The next statement after a pass
    // is the open.
    let owned: Bool = {
      shareLock.lock()
      defer { shareLock.unlock() }
      return connectEpoch == epoch
    }()
    guard owned else {
      return .failure(.superseded)
    }
    // Inbound messages belong to this connect's epoch. A handler left by an
    // earlier turn drops what arrives after the epoch moved, so a queued
    // window list cannot land on a later session.
    transport.onMessage = { [weak self] kind, payload in
      Task { @MainActor in
        guard let self, self.epochIsCurrent(epoch) else { return }
        self.handleMessage(kind, payload)
      }
    }
    // T3: open.
    do {
      try await transport.open(macId: macId)
    } catch let error as MirrorModuleError {
      // T4: failOpen as today; the mapped error is the outcome; no close.
      failOpen(epoch: epoch, macId: macId)
      return .failure(error)
    } catch {
      failOpen(epoch: epoch, macId: macId)
      return .failure(.timeout)
    }
    // T5: publish; T6: close on loss, then superseded.
    do {
      return .success(try publishConnected(epoch: epoch, macId: macId, macName: macName))
    } catch {
      await transport.close()
      return .failure(.superseded)
    }
  }

  /// Success step: throw `superseded` when the epoch moved, otherwise
  /// publish `connected` and open admission together with it.
  private func publishConnected(epoch: Int, macId: String, macName: String) throws -> [String: String] {
    shareLock.lock()
    defer { shareLock.unlock() }
    guard epoch == connectEpoch else {
      throw MirrorModuleError.superseded
    }
    connection = .connected(macId: macId, macName: macName, route: "nearby")
    connectedEpoch = epoch
    return ["macId": macId, "macName": macName]
  }

  /// A failed `open` never leaves the connection at `connecting`: when the
  /// epoch still owns the state, publish `closed` with reason `timeout` and
  /// no retry. A `connect` or `disconnect` that started during the open owns
  /// the state now, and this completion publishes nothing.
  private func failOpen(epoch: Int, macId: String) {
    shareLock.lock()
    defer { shareLock.unlock() }
    guard connectEpoch == epoch else { return }
    connection = .closed(macId: macId, reason: "timeout", message: nil, willRetry: false)
  }

  // MARK: - Inbound (§7.1)

  /// One message the transport read. Only the window list acts so far;
  /// pictures and goodbye land with the decoder and the transport.
  private func handleMessage(_ kind: MirrorWireKind, _ payload: Data) {
    switch kind {
    case .windowList:
      guard let list = try? JSONDecoder().decode(MirrorWindowList.self, from: payload) else {
        // A list that cannot be read is a withdrawal, not a reason to keep
        // the previous offer: nothing may fall back to legacy from it.
        withdrawWindowList()
        return
      }
      applyWindowList(list)
    default:
      break
    }
  }

  /// Publishes what kind 2 lets Mirror do now, by the one eligibility rule,
  /// and settles the pending first-frame request when the Mac definitively
  /// rejected it or withdrew the offer. A replacement share is untouched.
  private func applyWindowList(_ list: MirrorWindowList) {
    let eligibility = mirrorEligibility(list)
    shareLock.lock()
    windowList = list
    if let reserved = reservedGeneration, list.viewerModes?.generation != reserved {
      reservedGeneration = nil
    }
    let modes = list.viewerModes
    let rejected = list.locked == true || list.offConsole == true
      || modes.map { !$0.offersMirror || ($0.note != nil && $0.active != "mirror") } == true
    var pending: CheckedContinuation<Void, Error>?
    if rejected, pendingRequestGeneration != nil,
      pendingShareGeneration == pendingRequestShareGeneration {
      pending = retireShareLocked()
    }
    shareLock.unlock()
    if let pending {
      pending.resume(throwing: MirrorModuleError.notOffered)
      onShareEnded?()
    }
    publishSources(eligibility)
  }

  /// The transport gave a kind 2 this module cannot read: drop the offer and
  /// settle a pending request as withdrawn.
  private func withdrawWindowList() {
    shareLock.lock()
    windowList = nil
    reservedGeneration = nil
    var pending: CheckedContinuation<Void, Error>?
    if pendingRequestGeneration != nil,
      pendingShareGeneration == pendingRequestShareGeneration {
      pending = retireShareLocked()
    }
    shareLock.unlock()
    if let pending {
      pending.resume(throwing: MirrorModuleError.notOffered)
      onShareEnded?()
    }
    publishSources(MirrorEligibility())
  }

  /// The one place sources are written, from the same eligibility the
  /// writes read.
  private func publishSources(_ eligibility: MirrorEligibility) {
    var next = Sources()
    next.screenOffered = eligibility.share != .none
    next.displayId = eligibility.displayId
    next.displays = eligibility.displays
    next.canControl = eligibility.canControl
    next.inputPaused = eligibility.inputPaused
    next.windowOffered = eligibility.windowOffered
    sources = next
  }

  func disconnect() async {
    let (owned, macId, pending) = beginClose()
    // The epoch moved: the old Mac's list and sources are no longer this
    // session's. Published before the close can suspend.
    sources = Sources()
    pending?.resume(throwing: MirrorModuleError.cancelled)
    onShareEnded?()
    await transport?.close()
    finishClose(owned: owned, macId: macId)
  }

  /// Disconnect, first step, one critical section, before any I/O: bump the
  /// epoch, read the Mac id, and retire the share. The epoch move closes
  /// admission; the retire invalidates the share. They are the same step.
  private func beginClose() -> (
    owned: Int, macId: String?, pending: CheckedContinuation<Void, Error>?
  ) {
    shareLock.lock()
    connectEpoch += 1
    // Same invalidation as a connect: the cached offer belongs to the epoch
    // that just ended.
    windowList = nil
    reservedGeneration = nil
    let owned = connectEpoch
    let macId: String? = {
      switch connection {
      case let .connected(id, _, _): return id
      case let .connecting(id): return id
      case let .reconnecting(id, _): return id
      default: return nil
      }
    }()
    let pending = retireShareLocked()
    shareLock.unlock()
    return (owned, macId, pending)
  }

  /// Disconnect completion, one critical section: publish `closed` only when
  /// this close still owns the state. A connect or disconnect that started
  /// during the close owns it now, and this completion publishes nothing.
  private func finishClose(owned: Int, macId: String?) {
    shareLock.lock()
    defer { shareLock.unlock() }
    guard connectEpoch == owned, let macId else { return }
    connection = .closed(macId: macId, reason: "userDisconnected", message: nil, willRetry: false)
  }

  /// Reserve the next position on the ordered wire stream and run `work`
  /// after every earlier transport write finished. Synchronous: call at
  /// admission or invalidation so positions follow call order.
  private func enqueueWireWrite(_ work: @escaping () async -> Void) -> Task<Void, Never> {
    let gate = wireTurn
    let turn = Task { @MainActor in
      await gate?.value
      await work()
    }
    wireTurn = turn
    return turn
  }

  // MARK: - Sharing (§4.3)

  private func beginShare(
    target: String, epoch: Int? = nil, requestGeneration: String? = nil,
    send: @escaping (MirrorTransport) async throws -> Void
  ) async throws {
    let transport = try requireTransport()
    // The waiter is registered before the send, in the same critical
    // section that opens the generation: a frame that arrives inside the
    // send still finds its waiter. Admission is the first statement in
    // that section: a share may start only while the connected epoch is
    // current. The unlocked connection check above is gone. A late send
    // never touches the waiter's slot again — completion and invalidation
    // both take it under the lock.
    //
    // The start write reserves its position on the ordered wire stream
    // synchronously at admission (inside `openShare`): a stop that follows
    // the start waits for this transport write to finish first.
    let startWrite: (Int) async -> Void = { generation in
      do {
        try await send(transport)
      } catch {
        // The send failed: reject that same waiter, unless a replacement
        // already took the slot.
        self.failShare(matching: generation, error: MirrorModuleError.timeout)
      }
    }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      switch openShare(
        target: target, epoch: epoch, requestGeneration: requestGeneration,
        continuation: continuation, startWrite: startWrite
      ) {
      case .refused:
        continuation.resume(throwing: MirrorModuleError.notConnected)
      case .expired:
        continuation.resume(throwing: MirrorModuleError.notOffered)
      case let .opened(_, superseded):
        superseded?.resume(throwing: MirrorModuleError.superseded)
        onShareEnded?()
      }
    }
  }

  private enum OpenShare {
    case refused
    /// The list's one-shot generation was already used.
    case expired
    case opened(generation: Int, superseded: CheckedContinuation<Void, Error>?)
  }

  /// Opens a share generation: admission test first, then the waiter
  /// registration, all in one synchronous critical section. The start write
  /// reserves its position on the ordered wire stream here too, so a later
  /// stop waits for this transport write to finish.
  private func openShare(
    target: String,
    epoch: Int?,
    requestGeneration: String?,
    continuation: CheckedContinuation<Void, Error>,
    startWrite: @escaping (Int) async -> Void
  ) -> OpenShare {
    shareLock.lock()
    defer { shareLock.unlock() }
    // Admission is fenced to the epoch that published the list this write
    // was composed from, not merely to "some current epoch".
    guard connectedEpoch != 0 && connectedEpoch == connectEpoch,
      epoch == nil || connectedEpoch == epoch
    else {
      return .refused
    }
    // The viewer-mode generation is single-use: the host rotates it on every
    // begin or reject, so a second request with the cached one is refused
    // here before it reaches the Mac.
    if let requestGeneration {
      guard reservedGeneration != requestGeneration else { return .expired }
      reservedGeneration = requestGeneration
    }
    shareGeneration += 1
    let generation = shareGeneration
    let superseded = pendingShare
    pendingShare = continuation
    pendingShareGeneration = generation
    pendingRequestGeneration = requestGeneration
    pendingRequestShareGeneration = requestGeneration == nil ? nil : generation
    lastFrame = nil
    share = .starting(target: target)
    // The decoder callbacks capture this generation; callbacks from an
    // earlier share are discarded when they arrive. They hop to the main
    // actor, the same ordered queue as the send-failure handler, so the two
    // claims serialize in delivery order.
    decoder.onFirstFrame = { [weak self] size in
      guard let self else { return }
      Task { @MainActor in self.didDrawFirstFrame(size, generation: generation) }
    }
    decoder.onPictureSizeChanged = { [weak self] size in
      guard let self else { return }
      Task { @MainActor in self.didChangePictureSize(size, generation: generation) }
    }
    if requestGeneration != nil {
      // A Mac that neither draws nor answers must not leave the caller
      // waiting forever. The timeout settles only this generation's waiter.
      pendingTimeout?.cancel()
      pendingTimeout = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        guard !Task.isCancelled, let self else { return }
        self.failShare(matching: generation, error: MirrorModuleError.timeout)
      }
    }
    _ = enqueueWireWrite { await startWrite(generation) }
    return .opened(generation: generation, superseded: superseded)
  }

  /// Whether `epoch` still owns the connection, read under the lock.
  private func epochIsCurrent(_ epoch: Int) -> Bool {
    shareLock.lock()
    defer { shareLock.unlock() }
    return connectEpoch == epoch
  }

  /// The current kind 2 with the epoch that owns it, read under the lock.
  private func currentOffer() -> (epoch: Int, list: MirrorWindowList)? {
    shareLock.lock()
    defer { shareLock.unlock() }
    guard connectedEpoch != 0, connectedEpoch == connectEpoch, let list = windowList else {
      return nil
    }
    return (connectedEpoch, list)
  }

  /// Marks a one-shot viewer-mode generation used, under the lock and only
  /// for the epoch that published it.
  private func reserve(requestGeneration: String, epoch: Int) -> Bool {
    shareLock.lock()
    defer { shareLock.unlock() }
    guard connectEpoch == epoch, connectedEpoch == epoch,
      reservedGeneration != requestGeneration
    else { return false }
    reservedGeneration = requestGeneration
    return true
  }

  func shareScreen(displayId: String?, control: Bool? = nil) async throws {
    // One eligibility rule for publication and writes: kind 216 for a
    // viewer-mode list, kind 6 Desktop only for a genuine legacy one (§7.1).
    guard let offer = currentOffer() else { throw MirrorModuleError.notOffered }
    switch mirrorEligibility(offer.list).share {
    case .none:
      throw MirrorModuleError.notOffered
    case .legacyDesktop:
      guard displayId == nil, control != true, let payload = MirrorStreamSource.desktop.payload() else {
        throw MirrorModuleError.notOffered
      }
      try await beginShare(target: "screen", epoch: offer.epoch) { transport in
        try await transport.send(kind: .selectSource, payload: payload)
      }
    case .viewerMode:
      // A Control change on the running Mirror capture is the host's regrant:
      // the same picture generation, no restart, only keyframe recovery
      // (`StreamCoordinator.requestViewerMode`). It must not open a share
      // generation, clear readiness or wait for a first frame.
      if control != nil, let modes = offer.list.viewerModes, modes.active == "mirror",
        let mirror = modes.mirror, mirror.valid,
        displayId == nil || displayId == mirror.display {
        guard let transport = transport,
          let request = mirrorViewerModeRequest(
            windowList: offer.list, displayId: mirror.display, control: control),
          let payload = try? JSONEncoder().encode(request),
          case .connected = connection,
          reserve(requestGeneration: request.generation, epoch: offer.epoch)
        else { throw MirrorModuleError.notOffered }
        try await transport.send(kind: .viewerModeRequest, payload: payload)
        return
      }
      guard let request = mirrorViewerModeRequest(
        windowList: offer.list, displayId: displayId, control: control),
        let payload = try? JSONEncoder().encode(request)
      else { throw MirrorModuleError.notOffered }
      try await beginShare(
        target: "screen", epoch: offer.epoch, requestGeneration: request.generation
      ) { transport in
        try await transport.send(kind: .viewerModeRequest, payload: payload)
      }
    }
  }

  func shareWindow(offerId: String, choiceId: String) async throws {
    try await beginShare(target: "window") { transport in
      try await transport.send(kind: .windowPicker, payload: nil)
    }
  }

  func shareWindowId(_ windowId: Int) async throws {
    try await beginShare(target: "window") { transport in
      try await transport.send(kind: .selectSource, payload: nil)
    }
  }

  func stopSharing() async {
    // A viewer-mode list owns the source on the Mac: kind 6 `none` does not
    // stop Mirror (it only stops a scoped window share, and the server drops
    // kind 6 without a publication grant), so that stop stays local. A
    // genuine legacy list is the device's own source choice and gets the
    // explicit `none`.
    let negotiated: Bool = {
      shareLock.lock()
      defer { shareLock.unlock() }
      return windowList?.viewerModes != nil
    }()
    // Invalidate the generation, the cache and the view before teardown I/O.
    // The teardown write takes the next position on the ordered wire stream,
    // after any earlier transport write finished. The waiter above was
    // already failed immediately.
    invalidateShare(MirrorModuleError.cancelled)
    guard !negotiated, let transport = transport,
      let payload = MirrorStreamSource.none.payload()
    else { return }
    await enqueueWireWrite { try? await transport.send(kind: .selectSource, payload: payload) }.value
  }

  /// One retire routine, always called with the lock held. Returns the
  /// pending waiter; the caller fails it after releasing the lock. It has
  /// exactly three callers: stop, the first step of disconnect, and a send
  /// failure that wins its waiter.
  private func retireShareLocked() -> CheckedContinuation<Void, Error>? {
    shareGeneration += 1
    decoder.onFirstFrame = nil
    decoder.onPictureSizeChanged = nil
    pendingRequestGeneration = nil
    pendingRequestShareGeneration = nil
    pendingTimeout?.cancel()
    pendingTimeout = nil
    let pending = pendingShare
    pendingShare = nil
    lastFrame = nil
    // Under the same lock: a replacement share cannot slip between the
    // invalidation and the stand-down.
    share = .none
    return pending
  }

  /// Drops the waiter, the decoder callbacks, the cached frame and the share
  /// state, and tells the view to clear. The transport I/O that follows
  /// cannot resurrect them.
  private func invalidateShare(_ error: Error) {
    shareLock.lock()
    let pending = retireShareLocked()
    shareLock.unlock()
    pending?.resume(throwing: error)
    onShareEnded?()
  }

  /// Rejects the waiter only when it is still this generation's, retiring
  /// the failed share where it started: the phase goes `starting` → `none`,
  /// through the observer, and `ended` is not used. When the waiter is gone
  /// or belongs to a newer generation, a replacement keeps its waiter,
  /// callbacks and `starting` phase.
  private func failShare(matching generation: Int, error: Error) {
    shareLock.lock()
    guard pendingShareGeneration == generation, pendingShare != nil else {
      shareLock.unlock()
      return
    }
    let pending = retireShareLocked()
    shareLock.unlock()
    pending?.resume(throwing: error)
  }

  private func didDrawFirstFrame(_ size: MirrorGeometry.Size, generation: Int) {
    // Only the current generation completes its share; earlier shares were
    // stopped, disconnected or replaced. The waiter is taken under the same
    // lock that installs and invalidates it.
    shareLock.lock()
    guard generation == shareGeneration, case let .starting(target) = share else {
      shareLock.unlock()
      return
    }
    let viewTarget: AppShareMirrorView.ShareTarget = target == "window" ? .window : .screen
    let id = frameId
    frameId += 1
    lastFrame = (id, size, viewTarget)
    // The share state moves with the picture; emitted once via didSet.
    // Window labels come from the offer decode in a later round.
    share = target == "window"
      ? .sharingWindow(app: "", title: "", picture: size)
      : .sharingScreen(picture: size)
    let pending = pendingShareGeneration == generation ? pendingShare : nil
    pendingShare = nil
    pendingRequestGeneration = nil
    pendingRequestShareGeneration = nil
    pendingTimeout?.cancel()
    pendingTimeout = nil
    shareLock.unlock()
    onFirstFrame?(id, size, viewTarget)
    pending?.resume()
  }

  private func didChangePictureSize(_ size: MirrorGeometry.Size, generation: Int) {
    // A later frame of the same share changed size: apply §5.5 through the
    // view, publish the new share size, and never replay readiness.
    shareLock.lock()
    guard generation == shareGeneration else {
      shareLock.unlock()
      return
    }
    switch share {
    case .sharingScreen:
      share = .sharingScreen(picture: size)
    case let .sharingWindow(app, title, _):
      share = .sharingWindow(app: app, title: title, picture: size)
    default:
      shareLock.unlock()
      return
    }
    let id = lastFrame?.id
    if let last = lastFrame {
      lastFrame = (last.id, size, last.target)
    }
    shareLock.unlock()
    if let id {
      onPictureSizeChanged?(id, size)
    }
  }

  // MARK: - Pane changes (§5.5, §6)

  /// The view's bounds changed. Sends kind 9 with the new pane — and nothing
  /// else. Zoom commands, pinches and pans never come through here.
  func paneDidChange(_ pane: MirrorGeometry.Size, fps: Int, localCursor: Bool) {
    let changed = pane != self.pane || fps != self.fps || localCursor != self.localCursor
    self.pane = pane
    self.fps = fps
    self.localCursor = localCursor
    guard changed, case .connected = connection else { return }
    guard let message = mirrorViewportMessage(pane: pane, localCursor: localCursor, fps: fps) else {
      return
    }
    let payload = try? JSONEncoder().encode(message)
    Task { try? await self.transport?.send(kind: .viewport, payload: payload) }
  }

  /// A touch aimed at the Mac, already mapped back through zoom and pan.
  func sendInput(_ payload: Data?) {
    guard case .connected = connection else { return }
    Task { try? await self.transport?.send(kind: .input, payload: payload) }
  }

  /// Write one captured pointer release. Called as T1 of a connect turn, on
  /// the still-old transport: the turn runs strictly after the previous
  /// turn finished, and replacement opens wait behind it. No connection
  /// check — the entry bump already moved the state to `connecting`.
  private func sendRelease(_ payload: Data) async {
    guard let transport = transport else { return }
    try? await transport.send(kind: .input, payload: payload)
  }
}

enum MirrorModuleError: Error {
  case notConnected
  case pairingRequired
  case macOffline
  case notOffered
  case offerExpired
  case noPicture
  case superseded
  case cancelled
  case timeout

  var code: String {
    switch self {
    case .notConnected: return "notConnected"
    case .pairingRequired: return "pairingRequired"
    case .macOffline: return "macOffline"
    case .notOffered: return "notOffered"
    case .offerExpired: return "offerExpired"
    case .noPicture: return "noPicture"
    case .superseded: return "superseded"
    case .cancelled: return "cancelled"
    case .timeout: return "timeout"
    }
  }

  var message: String {
    switch self {
    case .notConnected: return "Not connected to this Mac."
    case .pairingRequired: return "Pair with this Mac first."
    case .macOffline: return "This Mac is offline."
    case .notOffered: return "This Mac is not offering that."
    case .offerExpired: return "That list is no longer live."
    case .noPicture: return "There is no picture to zoom."
    case .superseded: return "A newer connect took its place."
    case .cancelled: return "Cancelled."
    case .timeout: return "The Mac did not answer in time."
    }
  }
}
