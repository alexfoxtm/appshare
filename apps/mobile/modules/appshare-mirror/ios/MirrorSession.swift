import Foundation
import os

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
    var macApproval = false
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
  var viewCallbackOwner: UUID?
  weak var liveViewHost: AppShareMirrorView?

  var onCapturePointerRelease: (() -> Data?)?
  private(set) var lastFrame: (id: Int, size: MirrorGeometry.Size, target: AppShareMirrorView.ShareTarget)?
  var transport: MirrorTransport?
  let decoder: MirrorFrameDecoder

  typealias PictureGrant = MirrorPictureGrantTag

  private struct PendingShare {
    let id: UUID
    let generation: Int
    let request: MirrorViewerModeRequest
    let deadline: ContinuousClock.Instant
    let continuation: CheckedContinuation<Void, Error>
    let timeout: Task<Void, Never>
    let focus: MirrorRouteFocus?
    var sent = false
    var grant: PictureGrant?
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
  private let viewOnly: Bool
  private var routeSequence: UInt64 = 0
  private var pendingRoute: (token: String, macId: String, admission: MirrorModuleLifecycle.Admission?, selection: MirrorHomeSelection?)?
  private var unwatchPending: (@Sendable () -> Void)?
  private var unwatchLive: (@Sendable () -> Void)?
  private var closing = false
  private var pendingStartOutcome: HomeRouteFailure?
  private var link: (any MirrorLink)?
  private var transportTurn: Task<Result<[String: String], MirrorModuleError>, Never>?
  private var wireTurn: Task<Void, Never>?
  private var shareGeneration = 0
  private var frameId = 0
  private var pendingShare: PendingShare?
  private var pendingRegrant: PendingRegrant?
  private var runningPicture: PictureGrant?
  private var windowFocus: MirrorRouteFocus?
  private var pictureSequence: UInt64?
  private var windowList: MirrorWindowList?
  private let offerNow: () -> ContinuousClock.Instant
  private var offerWait: (deadline: ContinuousClock.Instant, timeout: Task<Void, Never>)?
  private var reservedGeneration: String?
  private var desiredViewport: MirrorViewportMessage?
  private var committedViewport: MirrorViewportMessage?
  private var updatePictureBinding: (@MainActor (PictureGrant?) -> Bool)?

  init(
    decoder: MirrorFrameDecoder = UnavailableFrameDecoder(), viewOnly: Bool = false,
    offerNow: @escaping () -> ContinuousClock.Instant = { .now }
  ) {
    self.decoder = decoder
    self.viewOnly = viewOnly
    self.offerNow = offerNow
  }

  nonisolated func isCurrent(owner: Int) -> Bool {
    connectionOwner.withLock { $0.epoch == owner && $0.admission?.failure == nil && $0.selection?.current() != false }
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
    return connectionOwner.withLock { owner in
      guard owner.admission?.failure == nil, owner.selection?.current() != false else { return nil }
      return owner.routeAttempt ?? "legacy-\(owner.epoch)"
    }
  }

  private var hasLiveOwner: Bool {
    guard !closing else { return false }
    switch connection {
    case .connecting, .connected, .reconnecting: return true
    case .idle, .closed: return false
    }
  }

  @discardableResult
  private func advanceEpoch(
    admission: MirrorModuleLifecycle.Admission? = nil, routeAttempt: String? = nil
  ) -> Int {
    pendingStartOutcome = nil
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
    pendingRoute = nil
    unwatchPending = nil
    if let selection {
      guard selection.current(), let remove = selection.observe({ [weak self] in
        Task { @MainActor in await self?.releaseRoute(token) }
      }) else { throw MirrorModuleError.homeRouteUnavailable }
      unwatchPending = remove
    }
    pendingRoute = (token, macId, admission, selection)
    return token
  }

  func connectRoute(macId: String, attempt: String, admission: MirrorModuleLifecycle.Admission? = nil)
    async throws -> [String: String]
  {
    guard let pendingRoute, pendingRoute.token == attempt,
      pendingRoute.macId == macId, pendingRoute.admission === admission
    else { throw MirrorModuleError.cancelled }
    self.pendingRoute = nil
    unwatchPending?()
    unwatchPending = nil
    guard pendingRoute.selection?.current() != false else { throw MirrorModuleError.homeRouteUnavailable }
    retireEndedAdmission()
    guard !hasLiveOwner else { throw MirrorModuleError.superseded }
    let turn = try beginConnect(macId: macId, macName: macId, admission: admission, routeAttempt: attempt, selection: pendingRoute.selection)
    return try await turn.value.get()
  }

  func releaseRoute(_ attempt: String) async {
    if pendingRoute?.token == attempt {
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
    guard live else { return }
    await closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")?.value
  }

  func disconnectRoute(_ token: String) async {
    guard ownerToken == token else { return }
    await closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")?.value
  }

  func stopSharingRoute(_ token: String) async {
    guard ownerToken == token, pendingShare != nil || runningPicture != nil else { return }
    await closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")?.value
  }

  private func beginConnect(
    macId: String, macName: String, admission: MirrorModuleLifecycle.Admission?, routeAttempt: String?,
    selection: MirrorHomeSelection? = nil
  ) throws -> Task<Result<[String: String], MirrorModuleError>, Never> {
    guard let transport else { throw MirrorModuleError.notConnected }
    if let failure = admission?.failure { throw failure }
    let owner = advanceEpoch(admission: admission, routeAttempt: routeAttempt)
    closing = false
    _ = retireConnection(error: .cancelled)
    if let selection {
      connectionOwner.withLock { $0.selection = selection }
      guard let remove = selection.observe({ [weak self] in
        Task { @MainActor in await self?.disconnect(expectedEpoch: owner) }
      }) else { throw MirrorModuleError.homeRouteUnavailable }
      unwatchLive = remove
    }
    let opening = Connection.connecting(macId: macId)
    if connection == opening { onConnection?(opening) }
    else { connection = opening }
    let previous = transportTurn
    let turn = Task { @MainActor in
      _ = await previous?.value
      return await self.open(transport, owner: owner, admission: admission, macId: macId, macName: macName)
    }
    transportTurn = turn
    return turn
  }

  private func open(
    _ transport: any MirrorTransport, owner: Int, admission: MirrorModuleLifecycle.Admission?, macId: String, macName: String
  ) async -> Result<[String: String], MirrorModuleError> {
    guard connectEpoch == owner else { return .failure(admission?.failure ?? .superseded) }
    do {
      if let failure = admission?.failure { throw failure }
      let opened = try await transport.open(
        macId: macId, selection: connectionOwner.withLock { $0.selection }, owner: owner,
        onMessage: { [weak self] inbound in
          guard inbound.owner == owner, admission?.failure == nil else { return }
          self?.receive(inbound)
        },
        onClose: { [weak self] goodbye in
          if let failure = admission?.failure {
            self?.closeConnection(
              expectedEpoch: owner, reason: failure.connectionReason, message: failure.message, error: failure)
          } else {
            self?.closeConnection(expectedEpoch: owner, reason: "networkLost", message: goodbye.message)
          }
        })
      guard isCurrent(owner: owner) else {
        await opened.close()
        throw admission?.failure ?? MirrorModuleError.superseded
      }
      link = opened
      // A list can arrive before open returns. Only a successful open starts the wait.
      if viewOnly, windowList == nil {
        let deadline = offerNow() + .seconds(3)
        let timeout = Task { @MainActor [weak self] in
          do { try await ContinuousClock().sleep(until: deadline) } catch { return }
          self?.expireOfferWait(owner: owner)
        }
        offerWait = (deadline, timeout)
      }
      connection = .connected(macId: macId, macName: macName, route: "nearby")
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
      let attempt = connectionOwner.withLock { $0.routeAttempt }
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
      connection = .closed(macId: macId, reason: failure.connectionReason, message: failure.message, willRetry: false)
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

  @discardableResult
  private func closeConnection(
    expectedEpoch: Int?, reason: String, message: String? = nil,
    error: MirrorModuleError = .cancelled, startOutcome: StartOutcome? = nil
  ) -> Task<Void, Never>? {
    guard !closing, expectedEpoch == nil || connectEpoch == expectedEpoch else { return nil }
    let macId: String
    switch connection {
    case let .connecting(id), let .connected(id, _, _), let .reconnecting(id, _): macId = id
    case .idle, .closed: return nil
    }
    let retiring = connectionOwner.withLock { $0 }
    let owner = advanceEpoch()
    if let startOutcome, let attempt = retiring.routeAttempt, let admission = retiring.admission,
      admission.failure == nil, macId.utf8.count <= 1024
    {
      pendingStartOutcome = HomeRouteFailure(
        epoch: owner, admission: admission, macId: macId, attempt: attempt, code: startOutcome.rawValue)
    }
    closing = true
    let close = retireConnection(error: error)
    return Task { @MainActor in
      await close?.value
      guard self.connectEpoch == owner else { return }
      // Release can retire the attempt while close is suspended. Publish only with its winning close.
      if let result = self.pendingStartOutcome, result.epoch == owner, result.admission.failure == nil {
        self.connectionOwner.withLock { $0.startOutcome = result }
      }
      self.pendingStartOutcome = nil
      self.closing = false
      self.connection = .closed(macId: macId, reason: reason, message: message, willRetry: false)
    }
  }

  /// Claim the old link and invalidate its writes in the same actor turn.
  /// The unstructured close outlives a cancelled caller or deadline task.
  private func retireConnection(error: MirrorModuleError) -> Task<Void, Never>? {
    unwatchLive?()
    unwatchLive = nil
    transportTurn?.cancel()
    let owned = link
    link = nil
    wireTurn = nil
    offerWait?.timeout.cancel()
    offerWait = nil
    windowList = nil
    reservedGeneration = nil
    let hadPicture = lastFrame != nil
    runningPicture = nil
    windowFocus = nil
    _ = updatePictureBinding?(nil)
    lastFrame = nil
    pictureSequence = nil
    committedViewport = nil
    share = .none
    sources = Sources()
    settleShare(error)
    settleRegrant(error)
    _ = onCapturePointerRelease?()
    if hadPicture { onShareEnded?() }
    return owned.map { owned in Task { @MainActor in await owned.close() } }
  }

  @discardableResult
  func expireOfferWait(owner: Int) -> Bool {
    guard let offerWait, isCurrent(owner: owner), offerNow() >= offerWait.deadline else { return false }
    closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered, startOutcome: .offerTimeout)
    return true
  }

  private func receive(_ inbound: MirrorInbound) {
    guard inbound.kind == .windowList, isCurrent(owner: inbound.owner) else { return }
    let list = try? JSONDecoder().decode(MirrorWindowList.self, from: inbound.payload)
    // The deadline also fences a late offer queued ahead of the timeout on MainActor.
    if expireOfferWait(owner: inbound.owner) { return }
    if windowFocus != nil {
      if !applyWindowState(list, owner: inbound.owner) {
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
      reservedGeneration = nil
      if viewOnly || pendingShare != nil || runningPicture != nil {
        closeConnection(
          expectedEpoch: inbound.owner, reason: "refused", error: .notOffered, startOutcome: outcome)
      } else {
        sources = Sources()
      }
      return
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
    if modes.generation != reservedGeneration { reservedGeneration = nil }
    applyHostState(modes, owner: inbound.owner)
    guard isCurrent(owner: inbound.owner) else { return }
    publishSources()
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
      reservedGeneration != windowList?.viewerModes?.generation
    else { return false }
    return connectionOwner.withLock { owner in
      owner.routeAttempt != nil && owner.admission != nil && owner.admission?.failure == nil
        && owner.selection?.current() == true
    }
  }

  private func publishSources() {
    guard let windowList, windowFocus == nil else { return }
    let eligibility = mirrorEligibility(windowList)
    sources = Sources(
      screenOffered: eligibility.share == .viewerMode, displayId: eligibility.displayId,
      displays: eligibility.displays, canControl: !viewOnly && eligibility.canControl,
      inputPaused: !viewOnly && eligibility.inputPaused, macApproval: canRequestWindow)
  }

  private func applyWindowState(_ list: MirrorWindowList?, owner: Int) -> Bool {
    guard let list, let single = list.viewerModes?.singleWindow,
      let previous = windowList, previous.launchID == list.launchID,
      windowFocus?.isActive == true, let request = single.request
    else { return false }

    if let accepted = pendingShare?.grant ?? runningPicture {
      guard single.phase == .granted, request == accepted.request,
        single.windowId == accepted.windowId, single.pictureScope == accepted.scope,
        list.windows.first?.bundleID == previous.windows.first?.bundleID,
        pictureGrant(owner: owner) == accepted
      else { return false }
      windowList = list
      return true
    }

    guard let pending = pendingShare, pending.sent, pending.request.singleWindow == 1,
      request == pending.request.generation, offerNow() < pending.deadline
    else { return false }
    if single.phase == .pending {
      windowList = list
      return true
    }
    guard previous.viewerModes?.singleWindow?.phase == .pending,
      single.phase == .granted, let scope = single.pictureScope, let id = single.windowId
    else { return false }
    let grant = PictureGrant(owner: owner, generation: pending.generation, scope: scope,
      request: request, windowId: id)
    windowList = list
    pendingShare?.grant = grant
    return updatePictureBinding?(grant) == true
  }

  private func applyHostState(_ modes: MirrorViewerModeState, owner: Int) {
    let mirror = modes.active == "mirror" ? modes.mirror : nil
    if let accepted = pendingShare?.grant, mirror?.pictureScope != accepted.scope {
      // A positive replacement already retired the running attachment.
      closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
      return
    }
    if let pending = pendingShare, pending.grant == nil, pending.sent,
      ContinuousClock.now < pending.deadline, modes.generation != pending.request.generation
    {
      if modes.note != nil {
        guard mirror?.pictureScope == runningPicture?.scope, mirror == nil || runningPicture != nil else {
          closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
          return
        }
        settleShare(.notOffered)
        if let runningPicture {
          if updatePictureBinding?(runningPicture) == false {
            closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
            return
          }
          enqueueViewport(replay: true)
        } else {
          share = .none
        }
      } else if let mirror, let scope = mirror.pictureScope, scope != runningPicture?.scope,
        matches(mirror, request: pending.request)
      {
        let grant = PictureGrant(owner: owner, generation: pending.generation, scope: scope)
        pendingShare?.grant = grant
        if updatePictureBinding?(grant) == false {
          closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
          return
        }
      }
    }
    if let pending = pendingRegrant, pending.sent, pending.picture == runningPicture,
      ContinuousClock.now < pending.deadline, modes.generation != pending.request.generation
    {
      if let mirror, mirror.pictureScope == pending.picture.scope, matches(mirror, request: pending.request) {
        settleRegrant(nil)
      } else if modes.note != nil {
        settleRegrant(.notOffered)
      }
    }
    // Before positive acceptance, the previous scope must still be active.
    if let runningPicture, pendingShare?.grant == nil, mirror?.pictureScope != runningPicture.scope {
      closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
    }
  }

  private func matches(_ mirror: MirrorMirrorGrant, request: MirrorViewerModeRequest) -> Bool {
    (request.display == nil || request.display == mirror.display)
      && (request.control == (mirror.controlScope != nil))
  }

  func shareScreen(
    displayId: String?, control: Bool? = nil, expectedOwner: String? = nil,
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
        guard case let .connected(macId, _, _) = connection, macId == focus.macId else {
          throw MirrorModuleError.superseded
        }
      }
      if let failure = connectionOwner.withLock({ $0.admission?.failure }) { throw failure }
      guard !viewOnly || control != true else { throw MirrorModuleError.notOffered }
      guard link != nil else { throw MirrorModuleError.notConnected }
      guard windowFocus == nil, pendingShare?.grant == nil else { throw MirrorModuleError.notOffered }
      guard let list = windowList, mirrorEligibility(list).share == .viewerMode,
        var request = mirrorViewerModeRequest(windowList: list, displayId: displayId, control: control ?? false),
        reservedGeneration != request.generation
      else { throw MirrorModuleError.notOffered }
      if selected && runningPicture == nil { request.display = nil }
      guard let payload = try? JSONEncoder().encode(request) else { throw MirrorModuleError.notOffered }
      if let picture = runningPicture, let modes = list.viewerModes, modes.active == "mirror",
        let mirror = modes.mirror, mirror.pictureScope == picture.scope, request.display == mirror.display
      {
        guard pendingShare == nil, pendingRegrant == nil else { throw MirrorModuleError.notOffered }
        reservedGeneration = request.generation
        beginRegrant(id, request: request, picture: picture, payload: payload,
          focus: focus, isAppActive: isAppActive, continuation: continuation)
      } else {
        reservedGeneration = request.generation
        beginShare(id, request: request, payload: payload,
          focus: focus, isAppActive: isAppActive, continuation: continuation)
      }
    }
  }

  func shareMacWindow(
    expectedOwner: String, focus: MirrorRouteFocus, isAppActive: @escaping @MainActor () -> Bool
  ) async throws {
    try await performShareOperation { id, continuation in
      guard focus.isActive, isAppActive() else { throw MirrorModuleError.cancelled }
      guard ownerToken == expectedOwner, case let .connected(macId, _, _) = connection,
        macId == focus.macId else { throw MirrorModuleError.superseded }
      guard canRequestWindow, let generation = windowList?.viewerModes?.generation
      else { throw MirrorModuleError.notOffered }
      let request = MirrorViewerModeRequest(generation: generation, mode: "windows", singleWindow: 1)
      let payload = try JSONEncoder().encode(request)
      windowFocus = focus
      reservedGeneration = generation
      beginShare(id, request: request, payload: payload, focus: focus, isAppActive: isAppActive,
        continuation: continuation)
    }
  }

  func shareWindow(offerId: String, choiceId: String, expectedOwner: String? = nil) async throws {
    if let expectedOwner, ownerToken != expectedOwner { throw MirrorModuleError.superseded }
    throw MirrorModuleError.notOffered
  }

  func shareWindowId(_ windowId: Int, expectedOwner: String? = nil) async throws {
    if let expectedOwner, ownerToken != expectedOwner { throw MirrorModuleError.superseded }
    throw MirrorModuleError.notOffered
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

  func retireRouteFocus(_ focus: MirrorRouteFocus) {
    if windowFocus === focus {
      closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")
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
    _ id: UUID, request: MirrorViewerModeRequest, payload: Data,
    focus: MirrorRouteFocus?, isAppActive: @escaping @MainActor () -> Bool,
    continuation: CheckedContinuation<Void, Error>
  ) {
    settleRegrant(.superseded)
    settleShare(.superseded)
    shareGeneration += 1
    let owner = connectEpoch
    let window = request.singleWindow == 1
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
      deadline: deadline, continuation: continuation, timeout: timeout, focus: focus)
    if window { sources = Sources() }
    else if sources.macApproval { sources.macApproval = false }
    if runningPicture == nil { share = .starting(target: window ? "window" : "screen") }
    enqueueWrite(.viewerModeRequest, payload: payload, focus: focus, isAppActive: isAppActive, authorize: { session, committing in
      guard let pending = session.pendingShare, pending.id == id, !pending.sent,
        (window ? session.offerNow() : ContinuousClock.now) < pending.deadline,
        pending.request.generation == session.windowList?.viewerModes?.generation
      else { return false }
      if committing { session.pendingShare?.sent = true }
      return true
    }, onFailure: { session in
      guard session.pendingShare?.id == id else { return }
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
    authorize: @escaping (MirrorSession, _ committing: Bool) -> Bool,
    onFailure: ((MirrorSession) -> Void)? = nil
  ) {
    guard let owned = link else { return }
    let owner = connectEpoch
    let previous = wireTurn
    wireTurn = Task { @MainActor [weak self] in
      await previous?.value
      guard let self, self.isCurrent(owner: owner), self.link === owned, authorize(self, false) else { return }
      do {
        try await owned.send(kind: kind, payload: payload, commit: { [weak self] write in
          guard let self, self.link === owned else { return false }
          let current = self.connectionOwner.withLock { $0 }
          guard current.epoch == owner else { return false }

          @MainActor func commit() -> Bool {
            guard current.selection?.current() != false, authorize(self, true) else { return false }
            write()
            return true
          }

          if let focus {
            guard isAppActive() else { return false }
            return focus.whileActive {
              if let admission = current.admission { return admission.whileActive { commit() } }
              return commit()
            }
          }
          guard current.admission?.failure == nil else { return false }
          return commit()
        })
      } catch {
        onFailure?(self)
      }
    }
  }

  func requestKeyframe(origin: PictureGrant, isCurrent: @escaping @MainActor () -> Bool) {
    enqueueWrite(.keyframeRequest, payload: nil, authorize: { session, _ in
      session.pictureGrant(owner: origin.owner) == origin && isCurrent()
    })
  }

  /// The adapter may tag new media only with a grant from this owner; the
  /// surface acknowledges that exact tag after accepting a decoded pixel.
  func pictureGrant(owner: Int) -> PictureGrant? {
    guard isCurrent(owner: owner), link != nil, let modes = windowList?.viewerModes else { return nil }
    if let windowFocus {
      guard windowFocus.isActive, let single = modes.singleWindow, single.phase == .granted,
        let grant = pendingShare?.grant ?? runningPicture,
        grant.owner == owner, grant.scope == single.pictureScope,
        grant.windowId == single.windowId, grant.request == single.request
      else { return nil }
      if let pendingShare, offerNow() >= pendingShare.deadline { return nil }
      return grant
    }
    guard modes.active == "mirror", let scope = modes.mirror?.pictureScope else { return nil }
    if let pendingShare {
      guard ContinuousClock.now < pendingShare.deadline, pendingShare.grant?.scope == scope else { return nil }
      return pendingShare.grant
    }
    return runningPicture?.scope == scope ? runningPicture : nil
  }

  @discardableResult
  func surfaceAccepted(_ grant: PictureGrant, sequence: UInt64, size: MirrorGeometry.Size) -> Bool {
    guard pictureGrant(owner: grant.owner) == grant,
      size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0
    else { return false }
    let target: AppShareMirrorView.ShareTarget
    let confirmed: Share
    if let id = grant.windowId {
      guard let window = windowList?.windows.first, window.id == id else { return false }
      target = .window
      confirmed = .sharingWindow(app: window.appName, title: window.title, picture: size)
    } else {
      target = .screen
      confirmed = .sharingScreen(picture: size)
    }
    if pendingShare != nil {
      let id = frameId
      frameId += 1
      runningPicture = grant
      pictureSequence = sequence
      lastFrame = (id, size, target)
      settleShare(nil)
      share = confirmed
      guard pictureGrant(owner: grant.owner) == grant else { return true }
      enqueueViewport(replay: true)
      onFirstFrame?(id, size, target)
    } else if let last = lastFrame, let pictureSequence, sequence > pictureSequence {
      self.pictureSequence = sequence
      guard last.size != size else { return true }
      lastFrame = (last.id, size, last.target)
      share = confirmed
      if pictureGrant(owner: grant.owner) == grant { onPictureSizeChanged?(last.id, size) }
    }
    return true
  }

  func paneDidChange(_ pane: MirrorGeometry.Size, fps: Int, localCursor: Bool) {
    guard let message = mirrorViewportMessage(pane: pane, localCursor: localCursor, fps: fps),
      desiredViewport != message
    else { return }
    desiredViewport = message
    enqueueViewport()
  }

  private func enqueueViewport(replay: Bool = false) {
    if replay { committedViewport = nil }
    guard pendingShare == nil, let picture = runningPicture, picture.windowId == nil,
      let message = desiredViewport, committedViewport != message,
      let payload = try? JSONEncoder().encode(message)
    else { return }
    enqueueWrite(.viewport, payload: payload, authorize: { session, committing in
      guard session.pendingShare == nil, session.pictureGrant(owner: picture.owner) == picture,
        session.desiredViewport == message, session.committedViewport != message
      else { return false }
      if committing { session.committedViewport = message }
      return true
    })
  }

  // Input remains disabled until the authenticated control and surface scopes are wired.
  func sendInput(_ payload: Data?) {}
}

enum MirrorModuleError: Error {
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
  case offerExpired
  case noPicture
  case superseded
  case cancelled
  case timeout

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
    case .offerExpired: return "That list is no longer live."
    case .noPicture: return "There is no picture to zoom."
    case .superseded: return "A newer connect took its place."
    case .cancelled: return "Cancelled."
    case .timeout: return "The Mac did not answer in time."
    }
  }
}
