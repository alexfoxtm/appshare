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
  /// first-frame request, plus the admitted mode and owner it was composed
  /// under, so a rejection or timeout settles it and never a replacement.
  private var pendingRequestGeneration: String?
  private var pendingRequestShareGeneration: Int?
  private var pendingTimeout: Task<Void, Never>?

  /// A Control change waiting for the host's matching list. It keeps the
  /// running picture: only the waiter is settled, never the share.
  private struct PendingRegrant {
    var continuation: CheckedContinuation<Void, Error>
    var requestGeneration: String
    var display: String
    var control: Bool
    var shareGeneration: Int
    var timeout: Task<Void, Never>?
  }
  private var pendingRegrant: PendingRegrant?

  /// The mode and owner of the share this session admitted, carried through
  /// stop, rejection and timeout so a later list cannot reclassify it.
  private var admittedMode: MirrorEligibility.Share?
  private var admittedEpoch: Int?
  private var admittedDisplay: String?
  private var admittedControl: Bool?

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
    let (_, displaced, hadShare, turn, regrant) = openEpoch(
      macId: macId, macName: macName, transport: transport)
    // The old Mac's sources are gone with its epoch; publish the empty set
    // before this connect can suspend.
    sources = Sources()
    regrant?.resume(throwing: MirrorModuleError.superseded)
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
    hadShare: Bool, turn: Task<Result<[String: String], MirrorModuleError>, Never>,
    regrant: CheckedContinuation<Void, Error>?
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
    let regrant = takeRegrantLocked()?.continuation
    let release = onCapturePointerRelease?()
    connection = .connecting(macId: macId)
    let epoch = connectEpoch
    let turn = enqueueTransportTurn {
      await self.runConnectTurn(epoch: epoch, macId: macId, macName: macName, release: release, transport: transport)
    }
    return (epoch, displaced, hadShare, turn, regrant)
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
    transport.onMessage = { [weak self] inbound in
      Task { @MainActor in
        // The owner travels with the message: an old socket delivered through
        // the newest callback still carries the old owner.
        guard let self, self.epochIsCurrent(inbound.owner) else { return }
        self.handleMessage(inbound.kind, inbound.payload)
      }
    }
    // T3: open.
    do {
      try await transport.open(macId: macId, owner: epoch)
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

  /// Publishes what kind 2 lets Mirror do now and applies the host's
  /// decision rule to the request that is actually outstanding:
  /// - a withdrawal (locked, off-console, Mirror no longer offered) ends it;
  /// - an outcome is read only from a *different* generation, so a sticky
  ///   note on the same offer changes nothing;
  /// - a matching active Mirror is acceptance (the picture still decides
  ///   readiness);
  /// - a note otherwise is a rejection.
  private func applyWindowList(_ list: MirrorWindowList) {
    let eligibility = mirrorEligibility(list)
    shareLock.lock()
    windowList = list
    if let reserved = reservedGeneration, list.viewerModes?.generation != reserved {
      reservedGeneration = nil
    }
    let modes = list.viewerModes
    let withdrawn = list.locked == true || list.offConsole == true
      || modes.map { !$0.offersMirror } == true
    var pending: CheckedContinuation<Void, Error>?
    var regrant: CheckedContinuation<Void, Error>?
    var regrantError: MirrorModuleError?
    if withdrawn {
      pending = retireShareLocked()
      if let taken = takeRegrantLocked() {
        regrant = taken.continuation
        regrantError = .notOffered
      }
    } else if let modes {
      if let request = pendingRequestGeneration, modes.generation != request {
        let matchesDisplay = admittedDisplay.map { modes.mirror?.display == $0 } ?? true
        let matchesControl = admittedControl.map { (modes.mirror?.controlScope != nil) == $0 } ?? true
        let accepted = modes.active == "mirror" && matchesDisplay && matchesControl
        if accepted {
          // The host took the request; the picture still owns readiness.
          pendingRequestGeneration = nil
          pendingRequestShareGeneration = nil
        } else if modes.note != nil {
          pending = retireShareLocked()
        }
      }
      if let current = pendingRegrant, modes.generation != current.requestGeneration {
        let matchesDisplay = modes.mirror?.display == current.display
        let matchesControl = (modes.mirror?.controlScope != nil) == current.control
        if modes.active == "mirror", matchesDisplay, matchesControl, modes.note == nil {
          regrant = takeRegrantLocked()?.continuation
        } else if modes.note != nil {
          if let taken = takeRegrantLocked() {
            regrant = taken.continuation
            regrantError = .notOffered
          }
        } else if modes.active != "mirror" {
          // The host left Mirror under the running share: end both.
          if let taken = takeRegrantLocked() {
            regrant = taken.continuation
            regrantError = .notOffered
          }
          pending = retireShareLocked()
        }
      }
    }
    shareLock.unlock()
    if let pending {
      pending.resume(throwing: MirrorModuleError.notOffered)
      onShareEnded?()
    }
    if let regrant {
      regrant.resume(with: regrantError.map { .failure($0) } ?? .success(()))
    }
    publishSources(eligibility)
  }

  /// The transport gave a kind 2 this module cannot read: drop the offer and
  /// settle a pending request as withdrawn.
  private func withdrawWindowList() {
    shareLock.lock()
    windowList = nil
    reservedGeneration = nil
    let pending = retireShareLocked()
    let regrant = takeRegrantLocked()
    shareLock.unlock()
    if let pending {
      pending.resume(throwing: MirrorModuleError.notOffered)
      onShareEnded?()
    }
    regrant?.continuation.resume(throwing: MirrorModuleError.notOffered)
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

  func disconnect(expectedEpoch: Int? = nil) async {
    await closeConnection(
      expectedEpoch: expectedEpoch, reason: "userDisconnected", message: nil)
  }

  /// Ends exactly the connection that owns `expectedEpoch` (or the current
  /// one), once: bump the epoch so no queued command from it can send,
  /// retire the share and any regrant, close the transport, and publish
  /// `closed` with `reason` if this close still owns the state.
  private func closeConnection(expectedEpoch: Int?, reason: String, message: String?) async {
    let entry: (owned: Int, macId: String?, pending: CheckedContinuation<Void, Error>?, regrant: PendingRegrant?)? = locked {
      if let expectedEpoch, connectEpoch != expectedEpoch { return nil }
      connectEpoch += 1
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
      return (owned, macId, retireShareLocked(), takeRegrantLocked())
    }
    guard let entry else { return }
    let (owned, macId, pending, regrant) = entry
    // The epoch moved: the old Mac's list and sources are no longer this
    // session's. Published before the close can suspend.
    sources = Sources()
    pending?.resume(throwing: MirrorModuleError.cancelled)
    regrant?.continuation.resume(throwing: MirrorModuleError.cancelled)
    onShareEnded?()
    await transport?.close()
    finishClose(owned: owned, macId: macId, reason: reason, message: message)
  }

  /// Close completion, one critical section: publish `closed` only when this
  /// close still owns the state. A connect or disconnect that started during
  /// the close owns it now, and this completion publishes nothing.
  private func finishClose(
    owned: Int, macId: String?, reason: String = "userDisconnected", message: String? = nil
  ) {
    shareLock.lock()
    defer { shareLock.unlock() }
    guard connectEpoch == owned, let macId else { return }
    connection = .closed(macId: macId, reason: reason, message: message, willRetry: false)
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
    target: String, epoch: Int? = nil, mode: MirrorEligibility.Share? = nil,
    requestGeneration: String? = nil, requestDisplay: String? = nil,
    requestControl: Bool? = nil,
    send: @escaping (MirrorTransport) async throws -> Void
  ) async throws {
    let transport = try requireTransport()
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
        target: target, epoch: epoch, mode: mode,
        requestGeneration: requestGeneration, requestDisplay: requestDisplay,
        requestControl: requestControl, continuation: continuation, startWrite: startWrite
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

  /// Opens a share generation: admission first, then the waiter and the
  /// one-shot reservation, all in one synchronous critical section. The
  /// start write takes its wire position here too, but it rechecks the
  /// owner before it transmits, so a stalled queue never releases a start
  /// for a connection or share that was replaced.
  private func openShare(
    target: String, epoch: Int?, mode: MirrorEligibility.Share?,
    requestGeneration: String?, requestDisplay: String?, requestControl: Bool?,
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
    admittedMode = mode
    admittedEpoch = epoch ?? connectedEpoch
    admittedDisplay = requestDisplay
    admittedControl = requestControl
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
    if mode != nil {
      // Every bounded share, legacy or negotiated, gets a deadline. A
      // legacy one is cancelled with kind 6 none; a negotiated one closes
      // its owning connection, because the Mac keeps capturing otherwise.
      pendingTimeout?.cancel()
      pendingTimeout = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        guard !Task.isCancelled, let self else { return }
        await self.expireShare(generation: generation)
      }
    }
    if let epoch {
      _ = enqueueOwnedWrite(epoch: epoch, shareGeneration: generation) {
        await startWrite(generation)
      }
    } else {
      _ = enqueueWireWrite { await startWrite(generation) }
    }
    return .opened(generation: generation, superseded: superseded)
  }

  /// One synchronous critical section. Async functions use this instead of
  /// calling lock() themselves, which Swift forbids from an async context.
  private func locked<R>(_ body: () -> R) -> R {
    shareLock.lock()
    defer { shareLock.unlock() }
    return body()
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
  private func reserveLocked(requestGeneration: String, epoch: Int) -> Bool {
    guard connectEpoch == epoch, connectedEpoch == epoch,
      reservedGeneration != requestGeneration
    else { return false }
    reservedGeneration = requestGeneration
    return true
  }

  /// The running local share's generation, if there is a picture to preserve.
  private func runningShareGenerationLocked() -> Int? {
    switch share {
    case .sharingScreen, .sharingWindow: return shareGeneration
    default: return nil
    }
  }

  private func runningShareGeneration() -> Int? {
    shareLock.lock()
    defer { shareLock.unlock() }
    return runningShareGenerationLocked()
  }

  func shareScreen(displayId: String?, control: Bool? = nil) async throws {
    // One eligibility rule for publication and writes: kind 216 for a
    // viewer-mode list, kind 6 Desktop only for a genuine legacy one (§7.1).
    guard let offer = currentOffer() else { throw MirrorModuleError.notOffered }
    let eligibility = mirrorEligibility(offer.list)
    switch eligibility.share {
    case .none:
      throw MirrorModuleError.notOffered
    case .legacyDesktop:
      guard displayId == nil, control != true, let payload = MirrorStreamSource.desktop.payload() else {
        throw MirrorModuleError.notOffered
      }
      try await beginShare(
        target: "screen", epoch: offer.epoch, mode: .legacyDesktop
      ) { transport in
        try await transport.send(kind: .selectSource, payload: payload)
      }
    case .viewerMode:
      // A Control change on the running Mirror capture is the host's
      // regrant: same picture generation, no restart, only keyframe
      // recovery (`StreamCoordinator.requestViewerMode`). Only a matching
      // running local share may take it, and it reports success only after
      // the host's matching list.
      if let control, let modes = offer.list.viewerModes, modes.active == "mirror",
        let mirror = modes.mirror, mirror.valid,
        displayId == nil || displayId == mirror.display,
        runningShareGeneration() != nil {
        guard let request = mirrorViewerModeRequest(
          windowList: offer.list, displayId: mirror.display, control: control),
          let payload = try? JSONEncoder().encode(request)
        else { throw MirrorModuleError.notOffered }
        try await regrant(
          request: request, payload: payload, display: mirror.display,
          control: control, epoch: offer.epoch)
        return
      }
      guard let request = mirrorViewerModeRequest(
        windowList: offer.list, displayId: displayId, control: control),
        let payload = try? JSONEncoder().encode(request)
      else { throw MirrorModuleError.notOffered }
      try await beginShare(
        target: "screen", epoch: offer.epoch, mode: .viewerMode,
        requestGeneration: request.generation, requestDisplay: request.display,
        requestControl: request.control
      ) { transport in
        try await transport.send(kind: .viewerModeRequest, payload: payload)
      }
    }
  }

  /// Sends one Control change to the running capture and reports success
  /// only after the host's matching list. The picture generation, readiness
  /// and frame cache are untouched.
  private func regrant(
    request: MirrorViewerModeRequest, payload: Data, display: String,
    control: Bool, epoch: Int
  ) async throws {
    guard let transport = transport else { throw MirrorModuleError.notConnected }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      let running: Int? = locked {
        guard pendingRegrant == nil, let running = runningShareGenerationLocked(),
          reserveLocked(requestGeneration: request.generation, epoch: epoch)
        else { return nil }
        var pending = PendingRegrant(
          continuation: continuation, requestGeneration: request.generation,
          display: display, control: control, shareGeneration: running, timeout: nil)
        pending.timeout = Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: 10_000_000_000)
          guard !Task.isCancelled else { return }
          self?.expireRegrant()
        }
        pendingRegrant = pending
        return running
      }
      guard let running else {
        continuation.resume(throwing: MirrorModuleError.notOffered)
        return
      }
      _ = enqueueOwnedWrite(epoch: epoch, shareGeneration: running) {
        try? await transport.send(kind: .viewerModeRequest, payload: payload)
      }
    }
  }

  /// Takes the pending regrant under the lock; the caller resumes it.
  private func takeRegrantLocked() -> PendingRegrant? {
    guard let regrant = pendingRegrant else { return nil }
    pendingRegrant = nil
    regrant.timeout?.cancel()
    return regrant
  }

  private func expireRegrant() {
    shareLock.lock()
    let regrant = takeRegrantLocked()
    shareLock.unlock()
    regrant?.continuation.resume(throwing: MirrorModuleError.timeout)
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

  /// Stops the share that this session admitted. The mode and connection
  /// come from that admission, never from the latest list: a later list
  /// cannot flip a negotiated stop into a legacy one or the reverse.
  func stopSharing(expectedEpoch: Int? = nil) async {
    let entry: (mode: MirrorEligibility.Share, epoch: Int, hadWork: Bool, pending: CheckedContinuation<Void, Error>?, regrant: PendingRegrant?, retired: Int)? = locked {
      if let expectedEpoch, connectEpoch != expectedEpoch { return nil }
      let mode = admittedMode
        ?? (windowList?.viewerModes != nil ? MirrorEligibility.Share.viewerMode : .legacyDesktop)
      let hadWork = pendingShare != nil || share != .none || pendingRegrant != nil
      let pending = retireShareLocked()
      let regrant = takeRegrantLocked()
      let retired = shareGeneration
      return (mode, connectEpoch, hadWork, pending, regrant, retired)
    }
    guard let entry else { return }
    let (mode, epoch, hadWork, pending, regrant, retiredGeneration) = entry
    guard hadWork else { return }
    pending?.resume(throwing: MirrorModuleError.cancelled)
    regrant?.continuation.resume(throwing: MirrorModuleError.cancelled)
    onShareEnded?()
    switch mode {
    case .viewerMode:
      // Kind 6 none does not end Mirror (it only stops a scoped window
      // share). Close exactly the owning connection so the Mac revokes its
      // publication and stops capturing.
      await closeConnection(expectedEpoch: epoch, reason: "userDisconnected", message: nil)
    case .legacyDesktop:
      guard let transport = transport, let payload = MirrorStreamSource.none.payload() else { return }
      await enqueueOwnedWrite(epoch: epoch, shareGeneration: retiredGeneration) {
        try? await transport.send(kind: .selectSource, payload: payload)
      }.value
    case .none:
      break
    }
  }

  /// One retire routine, always called with the lock held. Returns the
  /// pending waiter; the caller fails it after releasing the lock.
  private func retireShareLocked() -> CheckedContinuation<Void, Error>? {
    shareGeneration += 1
    decoder.onFirstFrame = nil
    decoder.onPictureSizeChanged = nil
    pendingRequestGeneration = nil
    pendingRequestShareGeneration = nil
    pendingTimeout?.cancel()
    pendingTimeout = nil
    admittedMode = nil
    admittedEpoch = nil
    admittedDisplay = nil
    admittedControl = nil
    let pending = pendingShare
    pendingShare = nil
    lastFrame = nil
    // Under the same lock: a replacement share cannot slip between the
    // invalidation and the stand-down.
    share = .none
    return pending
  }

  /// The pending share's deadline. It settles only that generation, then
  /// tears down exactly what the admitted mode needs: a negotiated Mirror
  /// closes its owning connection, a legacy Desktop is cancelled with kind 6
  /// none on the same connection.
  private func expireShare(generation: Int) async {
    let entry: (epoch: Int, mode: MirrorEligibility.Share, pending: CheckedContinuation<Void, Error>?, retired: Int)? = locked {
      guard pendingShareGeneration == generation, let mode = admittedMode else { return nil }
      let epoch = admittedEpoch ?? connectEpoch
      let pending = retireShareLocked()
      return (epoch, mode, pending, shareGeneration)
    }
    guard let entry else { return }
    let (epoch, mode, pending, retiredGeneration) = entry
    pending?.resume(throwing: MirrorModuleError.timeout)
    onShareEnded?()
    switch mode {
    case .viewerMode:
      await closeConnection(expectedEpoch: epoch, reason: "timeout", message: nil)
    case .legacyDesktop:
      guard let transport = transport, let payload = MirrorStreamSource.none.payload() else { return }
      await enqueueOwnedWrite(epoch: epoch, shareGeneration: retiredGeneration) {
        try? await transport.send(kind: .selectSource, payload: payload)
      }.value
    case .none:
      break
    }
  }

  /// A wire position that transmits only while `epoch` still owns the
  /// connection (and, when given, `expected` is still the share generation).
  /// The check and the send start in the same synchronous step, so a retired
  /// owner's command is dropped instead of crossing a replacement.
  private func enqueueOwnedWrite(
    epoch: Int, shareGeneration expected: Int? = nil,
    _ work: @escaping () async -> Void
  ) -> Task<Void, Never> {
    enqueueWireWrite { [weak self] in
      guard let self else { return }
      let owned = self.locked {
        self.connectEpoch == epoch && (expected == nil || self.shareGeneration == expected)
      }
      guard owned else { return }
      await work()
    }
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
