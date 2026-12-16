import CoreFoundation
import Foundation
import os
import UIKit

/// The Terminal presentation's current generation, readable from the dial's
/// `@Sendable` checks without hopping actors. A finished owner stays finished:
/// nothing restarts from an old prop, a rotation or a reattachment.
final class HomeTerminalOwner: @unchecked Sendable {
  private struct State {
    var epoch = 0
    var active = false
    var selection: MirrorHomeSelection?
    var admission: HomeTerminalAdmission.Owner?
  }

  private let ownerToken: String
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(owner: String) { ownerToken = owner }

  func begin(admission: HomeTerminalAdmission.Owner) -> Int {
    state.withLock {
      $0.epoch += 1
      $0.active = true
      $0.selection = nil
      $0.admission = admission
      return $0.epoch
    }
  }

  func setSelection(_ selection: MirrorHomeSelection) {
    state.withLock { $0.selection = selection }
  }

  /// Epoch, activity and selection only. The caller owns the admission gate
  /// and checks it separately, so this never nests the admission lock.
  func isCurrentWithoutAdmission(_ epoch: Int) -> Bool {
    let snapshot = state.withLock { (epoch: $0.epoch, active: $0.active, selection: $0.selection) }
    guard snapshot.epoch == epoch, snapshot.active else { return false }
    return snapshot.selection?.current() != false
  }

  func isCurrent(_ epoch: Int) -> Bool {
    let snapshot = state.withLock {
      (epoch: $0.epoch, active: $0.active, selection: $0.selection, admission: $0.admission)
    }
    guard snapshot.epoch == epoch, snapshot.active, let admission = snapshot.admission else {
      return false
    }
    guard snapshot.selection?.current() != false else { return false }
    return HomeTerminalAdmission.shared.isActive(
      owner: admission.owner, generation: admission.generation)
  }

  func finish() {
    state.withLock {
      $0.active = false
      $0.epoch += 1
      $0.selection = nil
      $0.admission = nil
    }
  }
}

/// One dedicated, non-resumable Terminal attachment. It reuses the authenticated
/// Home ticket and the existing live-transport framing, but has its own Hello,
/// its own strict kind 2/210 parser and no picture, window or kind 8 path.
@MainActor
final class HomeTerminalSession {
  enum Outcome {
    case ended, unavailable, closed, failed
  }

  private enum Phase: String {
    case connecting, waiting, opening, ready, ended, unavailable, closed, failed
  }

  private enum WaitKind {
    case offer, grant, opened
  }

  private enum Failure: Error {
    case unavailable, closed, failed
  }

  private let ownerToken: String
  private let admission: HomeTerminalAdmission.Owner
  private let owner: HomeTerminalOwner
  private let onStatus: ([String: Any]) -> Void
  private let onOutput: (Data) -> Void
  private let isAttached: () -> Bool
  private let grid: () -> (cols: Int, rows: Int)

  private var epoch = 0
  private var task: Task<Void, Never>?
  private var link: (any MirrorLink)?
  private var unwatch: (@Sendable () -> Void)?
  private var waiter: (kind: WaitKind, continuation: CheckedContinuation<Void, Error>)?
  private var waitTimeout: Task<Void, Never>?
  private var openExpiry: Task<Void, Never>?
  private var writer: Task<Void, Never>?
  // User input is fenced by a generation: every suspend and resume is a new
  // episode, so a chunk still queued in the link can never commit after resume.
  private var inputFence = HomeTerminalInputFence()
  private var pendingInput = HomeTerminalPendingInput()
  // The opened/closed state of bracketed pastes, so a suspension can restore
  // the program's paste mode instead of leaving it waiting for a closer.
  private var pasteTracker = HomeTerminalPaste.Tracker()
  private var pendingResize: HomeTerminalGrid?
  private var lastSentGrid: HomeTerminalGrid?
  private var inFlightResize: HomeTerminalGrid?
  private var desiredGrid: HomeTerminalGrid?
  private var offerGeneration: String?
  private var pendingGeneration: String?
  private var launchID: String?
  private var attachment: UUID?
  private var consentDeadline: ContinuousClock.Instant?
  private var sawPending = false
  private var openSent = false
  private var openedReceived = false
  private var openingDeadline: ContinuousClock.Instant?
  private var initialOutput = Data()
  private var opened = false
  private var finished = false
  private var phase: Phase = .connecting
  private var outputFilter = HomeTerminalOutputFilter()

  init(
    owner: String, admission: HomeTerminalAdmission.Owner, onStatus: @escaping ([String: Any]) -> Void,
    onOutput: @escaping (Data) -> Void, isAttached: @escaping () -> Bool,
    grid: @escaping () -> (cols: Int, rows: Int)
  ) {
    ownerToken = owner
    self.admission = admission
    self.owner = HomeTerminalOwner(owner: owner)
    self.onStatus = onStatus
    self.onOutput = onOutput
    self.isAttached = isAttached
    self.grid = grid
  }

  /// Admits one presentation. A second call for this object is refused.
  func start(macId: String, revision: String) {
    guard task == nil, !finished else { return }
    epoch = owner.begin(admission: admission)
    let epoch = self.epoch
    onStatus(["owner": ownerToken, "phase": Phase.connecting.rawValue])
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.run(macId: macId, revision: revision, epoch: epoch)
    }
  }

  /// The renderer's latest valid measurement. Before `opened` it is only the
  /// desired grid for the open handoff; after it, the queued resize decides.
  func updateGrid(cols: Int, rows: Int) {
    guard HomeTerminalFrame.validSize(columns: cols, rows: rows) else { return }
    let update = HomeTerminalGrid(cols: cols, rows: rows)
    desiredGrid = update
    guard opened else { return }
    switch HomeTerminalResize.decide(
      committed: lastSentGrid, pending: pendingResize, inFlight: inFlightResize, update: update)
    {
    case .superseded:
      // Returning to the committed grid supersedes an unsent resize.
      pendingResize = nil
    case .unchanged:
      return
    case .pending(let next):
      pendingResize = next
      pumpWrites()
    }
  }

  /// Native keyboard input only. Nothing here reaches JavaScript.
  func sendInput(_ data: Data) {
    let input = inputFence.snapshot()
    guard !finished, opened, input.active, attachment != nil, owner.isCurrent(epoch),
      isAttached(), UIApplication.shared.applicationState == .active, !data.isEmpty
    else { return }
    enqueue(data, isReply: false)
  }

  enum PasteOutcome: Equatable {
    case sent
    /// Not now: covered, suspended, ended, replaced or detached.
    case refused
    /// Over the Mac's safe waiting-input bound: nothing was queued.
    case tooLong
  }

  /// Bytes already queued for the Mac, counted against the paste cap.
  var pendingInputBytes: Int { pendingInput.bytes }

  /// One encoded paste as ordinary fenced user input. It never takes the
  /// fatal queue path: a paste that does not fit the 32 KiB Mac bound is
  /// refused whole, never silently truncated. The tracker remembers an opened
  /// bracketed paste so a suspension can close it.
  func sendPaste(_ encoded: Data, bracketed: Bool) -> PasteOutcome {
    let input = inputFence.snapshot()
    guard !finished, opened, input.active, attachment != nil, owner.isCurrent(epoch),
      isAttached(), UIApplication.shared.applicationState == .active, !encoded.isEmpty
    else { return .refused }
    guard HomeTerminalPaste.admits(encodedBytes: encoded.count, pendingInputBytes: pendingInput.bytes)
    else { return .tooLong }
    let frames = HomeTerminalPaste.frames(encoded)
    guard !frames.isEmpty,
      frames.allSatisfy({ (1...HomeTerminalLimits.maxChunkBytes).contains($0.count) })
    else { return .refused }
    // The tracker is told by the writer when each frame commits, so a second
    // paste queued behind the first opens only after the first closer.
    for (index, frame) in frames.enumerated() {
      let mark: HomeTerminalPendingInput.Entry.PasteMark
      if !bracketed {
        mark = .none
      } else if frames.count == 1 {
        mark = .whole
      } else if index == 0 {
        mark = .opener
      } else if index == frames.count - 1 {
        mark = .closer
      } else {
        mark = .frame
      }
      pendingInput.append(frame, paste: mark)
    }
    pumpWrites()
    return .sent
  }

  /// A VT reply from the renderer: terminal-generated state, not user input.
  /// It is kept while user input is suspended and written for the exact kept
  /// attachment, so a covered or interrupted Terminal never loses the Mac's
  /// terminal state. Its write still needs the attachment and owner, but not
  /// the foreground the user's own input needs.
  func sendReply(_ data: Data) {
    guard !finished, opened, attachment != nil, owner.isCurrent(epoch), isAttached(),
      !data.isEmpty
    else { return }
    enqueue(data, isReply: true)
  }

  private func enqueue(_ data: Data, isReply: Bool) {
    guard pendingInput.bytes + data.count <= HomeTerminalLimits.maxPendingInputBytes else {
      end(.failed)
      return
    }
    var remaining = data
    while !remaining.isEmpty {
      let chunk = Data(remaining.prefix(HomeTerminalLimits.maxChunkBytes))
      pendingInput.append(chunk, isReply: isReply)
      remaining = remaining.dropFirst(chunk.count)
    }
    pumpWrites()
  }

  /// Stops user input for a short foreground loss. Queued user input is dropped,
  /// never replayed after resume; queued VT replies and output stay live under
  /// the cover. A bracketed paste cut open gets its closer queued as a reply so
  /// the program leaves paste mode.
  func suspendInput() {
    inputFence.setActive(false)
    pendingInput.removeUserInput()
    if let closers = pasteTracker.closersForSuspension() {
      pendingInput.append(closers, isReply: true)
      pumpWrites()
    }
  }

  /// Re-enables input only for the exact kept attachment, still current. The
  /// resume is a new generation: nothing authorized before it can authorize
  /// input now.
  func resumeInput() -> Bool {
    guard !finished, opened, attachment != nil, owner.isCurrent(epoch), isAttached(),
      UIApplication.shared.applicationState == .active
    else { return false }
    inputFence.setActive(true)
    pumpWrites()
    return true
  }

  /// The current input episode for the JS presentation. Never opens one.
  func inputState() -> HomeTerminalInputFence.State { inputFence.snapshot() }

  /// Read-only reconciliation for a delayed JS focus event: the exact kept
  /// attachment's interactive input, or nothing.
  func currentInteractiveInput() -> HomeTerminalInputFence.State? {
    guard !finished, opened, attachment != nil, owner.isCurrent(epoch), isAttached(),
      UIApplication.shared.applicationState == .active
    else { return nil }
    let input = inputFence.snapshot()
    return inputFence.allows(input.generation) ? input : nil
  }

  /// A fixed toolbar key is accepted only from the generation the JS saw.
  func allowsToolbar(_ generation: UInt64?) -> Bool {
    guard !finished, opened, owner.isCurrent(epoch) else { return false }
    return inputFence.allowsToolbar(generation)
  }

  /// Closes the exact link, wipes the grant and publishes one final phase.
  func end(_ outcome: Outcome) {
    guard !finished else { return }
    finished = true
    // Invalidate the exact owner before any asynchronous close or wipe.
    owner.finish()
    unwatch?()
    unwatch = nil
    task?.cancel()
    task = nil
    writer?.cancel()
    writer = nil
    waitTimeout?.cancel()
    waitTimeout = nil
    openExpiry?.cancel()
    openExpiry = nil
    pendingInput.removeAll()
    pendingResize = nil
    inFlightResize = nil
    let pendingWaiter = waiter
    waiter = nil
    pendingWaiter?.continuation.resume(throwing: CancellationError())
    let owned = link
    link = nil
    let closeFrame: Data? = {
      guard let attachment = attachment, openSent else { return nil }
      return HomeTerminalFrame(id: attachment, command: .close).encoded()
    }()
    attachment = nil
    openingDeadline = nil
    initialOutput.removeAll()
    opened = false
    openSent = false
    publishFinal(outcome)
    guard let owned else { return }
    // Cleanup outlives the caller. The close frame is the exact attachment's;
    // then the link is revoked even if the write cannot complete.
    Task { @MainActor in
      if let closeFrame {
        _ = try? await owned.send(kind: .terminalSession, payload: closeFrame, commit: { write in
          write()
          return true
        })
      }
      await owned.close()
    }
  }

  // MARK: - Lifecycle

  private func run(macId: String, revision: String, epoch: Int) async {
    do {
      try check(epoch)
      // The installed Home binding and its own switches, not another route.
      guard MirrorSessionStore.shared.home != nil, HomeRouteGate.eligible else {
        throw Failure.unavailable
      }
      let selection = try await MirrorHomeBinding.select(macId: macId, revision: revision)
      try check(epoch)
      // Only a durable saved row is authoritative: the binding reports saved
      // Wi-Fi and embedded Network rows, never a legacy projection.
      guard selection.savedWiFi() else { throw Failure.unavailable }
      owner.setSelection(selection)
      guard let unwatch = selection.observe({ [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.end(.closed)
        }
      }) else { throw Failure.unavailable }
      self.unwatch = unwatch

      let info = Bundle.main.infoDictionary ?? [:]
      let version = (info["CFBundleShortVersionString"] as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let build = (info["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let device = UIDevice.current.model.trimmingCharacters(in: .whitespacesAndNewlines)
      // All six Hello fields must be real before any dial.
      guard let version, !version.isEmpty, let build, !build.isEmpty, !device.isEmpty else {
        throw Failure.unavailable
      }
      var hello = MirrorNegotiatedHello(
        appVersion: version, build: build, protocolVersion: 1, device: device)
      // The dedicated link asks for Terminal only: no window, no other grant.
      hello.singleWindow = nil
      hello.terminalConsent = 1
      let transport = MirrorLiveTransport(
        dial: MirrorHomeBinding.dial,
        hello: hello,
        isCurrentOwner: { [weak self] candidate in
          guard let self else { return false }
          return candidate == epoch && self.owner.isCurrent(candidate)
        },
        terminalMode: true,
        openTimeout: .seconds(15))
      let link = try await transport.open(
        macId: macId, selection: selection, owner: epoch,
        helloCommit: { [weak self] write in
          guard let self else { return false }
          return self.handoff(epoch: epoch) { write() }
        },
        onMessage: { [weak self] inbound in self?.receive(inbound, epoch: epoch) },
        onClose: { [weak self] _ in self?.end(.closed) })
      try check(epoch)
      self.link = link

      try await wait(.offer, until: ContinuousClock.now + .seconds(10))
      try await requestConsent(epoch: epoch)
      guard let deadline = consentDeadline else { throw Failure.failed }
      try await wait(.grant, until: deadline)
      try check(epoch)
      // The 65-second approval deadline is checked again at the actual open
      // handoff, not only when the grant arrived.
      guard ContinuousClock.now < deadline else { throw Failure.failed }
      guard let attachment = attachment else { throw Failure.failed }
      publish(.opening)
      // The local open wait is capped by the original approval deadline, and
      // it stays armed through the write so a stalled send cannot extend it.
      let openedDeadline = min(deadline, ContinuousClock.now + .seconds(8))
      openingDeadline = openedDeadline
      armOpenExpiry(openedDeadline)
      try await sendOpen(epoch: epoch, attachment: attachment, deadline: openedDeadline)
      try await wait(.opened, until: openedDeadline)
      try check(epoch)
      guard openSent, openedReceived, ContinuousClock.now < openedDeadline else { throw Failure.failed }
      guard HomeTerminalAdmission.shared.deliver(admission, {
        guard !finished, ContinuousClock.now < openedDeadline else { return }
        opened = true
        openingDeadline = nil
        openExpiry?.cancel()
        openExpiry = nil
        publish(.ready)
      }), opened, !finished else { throw Failure.closed }
      if !initialOutput.isEmpty {
        let held = initialOutput
        initialOutput = Data()
        displayOutput(held)
      }
      guard !finished else { return }
      let current = grid()
      updateGrid(cols: current.cols, rows: current.rows)
    } catch let failure as Failure {
      finish(failure)
    } catch let error as MirrorModuleError {
      switch error {
      case .homeRouteUnavailable, .homeRouteAmbiguous, .homeIdentityUnavailable, .homePinMismatch,
        .homeProtocolMismatch, .notOffered:
        end(.unavailable)
      case .timeout:
        end(.failed)
      default:
        end(.closed)
      }
    } catch is CancellationError {
      end(.closed)
    } catch {
      end(.failed)
    }
  }

  private func finish(_ failure: Failure) {
    switch failure {
    case .unavailable: end(.unavailable)
    case .closed: end(.closed)
    case .failed: end(.failed)
    }
  }

  private func check(_ epoch: Int) throws {
    guard self.epoch == epoch, owner.isCurrent(epoch), isAttached(),
      UIApplication.shared.applicationState == .active
    else { throw Failure.closed }
  }

  /// The last non-UI validity check and the actual socket handoff in one
  /// step against the exact admission. UIKit, attachment, deadline and scene
  /// checks run outside the lock; `recheck` and `write` must not touch UI or
  /// take the admission lock.
  private func handoff(
    epoch: Int, deadline: ContinuousClock.Instant? = nil, requiresForeground: Bool = true,
    recheck: () -> Bool = { true }, write: () -> Void
  ) -> Bool {
    guard self.epoch == epoch, !finished, isAttached(),
      !requiresForeground || UIApplication.shared.applicationState == .active,
      deadline.map({ ContinuousClock.now < $0 }) ?? true
    else { return false }
    return HomeTerminalAdmission.shared.whileActive(
      owner: admission.owner, generation: admission.generation
    ) {
      guard !self.finished, self.owner.isCurrentWithoutAdmission(epoch),
        deadline.map({ ContinuousClock.now < $0 }) ?? true, recheck()
      else { return false }
      write()
      return true
    }
  }

  private func publish(_ next: Phase) {
    guard phase != next, !isTerminal, allowed(next) else { return }
    phase = next
    onStatus(["owner": ownerToken, "phase": next.rawValue])
  }

  private var isTerminal: Bool {
    switch phase {
    case .ended, .unavailable, .closed, .failed: return true
    case .connecting, .waiting, .opening, .ready: return false
    }
  }

  private func allowed(_ next: Phase) -> Bool {
    switch (phase, next) {
    case (_, .ended), (_, .unavailable), (_, .closed), (_, .failed): return true
    case (.connecting, .waiting), (.waiting, .opening), (.opening, .ready): return true
    default: return false
    }
  }

  private func publishFinal(_ outcome: Outcome) {
    switch outcome {
    case .ended: publish(.ended)
    case .unavailable: publish(.unavailable)
    case .closed: publish(.closed)
    case .failed: publish(.failed)
    }
  }

  // MARK: - Waiting

  private func wait(_ kind: WaitKind, until deadline: ContinuousClock.Instant) async throws {
    if finished { throw CancellationError() }
    switch kind {
    case .offer where offerGeneration != nil, .grant where attachment != nil,
      .opened where openedReceived:
      return
    default:
      break
    }
    guard waiter == nil else { throw Failure.failed }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      waiter = (kind, continuation)
      waitTimeout = Task { @MainActor [weak self] in
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        self?.expire(kind)
      }
    }
  }

  private func resume(_ kind: WaitKind) {
    guard let current = waiter, current.kind == kind else { return }
    waiter = nil
    waitTimeout?.cancel()
    waitTimeout = nil
    current.continuation.resume()
  }

  private func expire(_ kind: WaitKind) {
    guard waiter?.kind == kind else { return }
    end(.failed)
  }

  private func armOpenExpiry(_ deadline: ContinuousClock.Instant) {
    openExpiry?.cancel()
    openExpiry = Task { @MainActor [weak self] in
      do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
      guard let self, !self.opened else { return }
      self.end(.failed)
    }
  }

  // MARK: - Inbound

  private func receive(_ inbound: MirrorInbound, epoch: Int) {
    // A stale socket owner is dropped; a lost owner closes instead of silently
    // discarding output or an ended frame and resuming with stale state.
    guard !finished, inbound.owner == epoch else { return }
    // A bounded suspension keeps the attachment, so output is still received
    // under the cover; a real background or retirement fails `isAttached`.
    guard owner.isCurrent(epoch), isAttached() else {
      end(.closed)
      return
    }
    switch inbound.kind {
    case .windowList: receiveCatalog(inbound.payload)
    case .terminalSession: receiveTerminal(inbound.payload)
    case .goodbye: break
    default: end(.failed)
    }
  }

  private func receiveCatalog(_ payload: Data) {
    if offerGeneration == nil {
      if HomeTerminalCatalog.isWaitingList(payload) { return }
      guard let catalog = HomeTerminalCatalog.parse(payload), case .offered = catalog.consent else {
        end(.unavailable)
        return
      }
      offerGeneration = catalog.generation
      launchID = catalog.launchID
      resume(.offer)
      return
    }
    guard let catalog = HomeTerminalCatalog.parse(payload), catalog.launchID == launchID else {
      end(.failed)
      return
    }
    switch catalog.consent {
    case .offered:
      // Denied, withdrawn or replaced: the exact link closes, never a fallback.
      end(.unavailable)
    case .pending(let request):
      guard !sawPending, phase == .waiting, request == offerGeneration,
        catalog.generation != offerGeneration
      else { end(.failed); return }
      sawPending = true
      pendingGeneration = catalog.generation
    case .granted(let request, let attachment):
      guard sawPending, phase == .waiting, request == offerGeneration,
        let pending = pendingGeneration, catalog.generation != pending,
        catalog.generation != request, attachment != pending,
        let deadline = consentDeadline, ContinuousClock.now < deadline, self.attachment == nil,
        let id = UUID(uuidString: attachment)
      else { end(.failed); return }
      self.attachment = id
      resume(.grant)
    }
  }

  private func displayOutput(_ data: Data) {
    let filtered = outputFilter.filter(data)
    guard !filtered.isEmpty else { return }
    guard HomeTerminalAdmission.shared.deliver(admission, {
      if !finished, opened, isAttached() { onOutput(Data(filtered)) }
    }) else { end(.closed); return }
  }

  private func receiveTerminal(_ payload: Data) {
    guard let frame = HomeTerminalFrame.decode(payload, from: .host), let attachment = attachment,
      frame.id == attachment
    else { end(.failed); return }
    switch frame.command {
    case .opened:
      // One absolute approval deadline covers the early response too: an
      // opened at second 64 is accepted, one at second 66 is not.
      guard phase == .opening, openSent, !openedReceived, let deadline = openingDeadline,
        ContinuousClock.now < deadline
      else { end(.failed); return }
      openedReceived = true
      resume(.opened)
    case .output(let data):
      if opened {
        displayOutput(data)
      } else {
        // A reply can beat completion of the open write. Preserve order,
        // but do not render or generate VT replies until both are complete.
        guard openedReceived, let deadline = openingDeadline, ContinuousClock.now < deadline,
          initialOutput.count + data.count <= 64 * 1024
        else { end(.failed); return }
        initialOutput.append(data)
      }
    case .ended(let reason):
      switch reason {
      case .exited: end(.ended)
      case .failed: end(.failed)
      case .unavailable, .busy, .locked, .missing: end(.unavailable)
      case .disconnected, .paused: end(.closed)
      }
    default:
      end(.failed)
    }
  }

  // MARK: - Outbound

  private func currentGrid() -> HomeTerminalGrid? {
    if let desiredGrid { return desiredGrid }
    let size = grid()
    guard HomeTerminalFrame.validSize(columns: size.cols, rows: size.rows) else { return nil }
    return HomeTerminalGrid(cols: size.cols, rows: size.rows)
  }

  private func requestConsent(epoch: Int) async throws {
    guard let link = link, let offer = offerGeneration else { throw Failure.failed }
    let payload = try JSONEncoder().encode(HomeTerminalModeRequest(generation: offer))
    guard payload.count <= 256 else { throw Failure.failed }
    // One fixed client deadline from the request; pending never refreshes it.
    let deadline = ContinuousClock.now + .seconds(65)
    consentDeadline = deadline
    publish(.waiting)
    do {
      try await link.send(kind: .viewerModeRequest, payload: payload, commit: { [weak self] write in
        guard let self else { return false }
        return self.handoff(
          epoch: epoch, deadline: deadline,
          recheck: {
            self.link === link && self.offerGeneration == offer && self.phase == .waiting
          },
          write: { write() })
      })
    } catch {
      throw Failure.failed
    }
  }

  private func sendOpen(
    epoch: Int, attachment: UUID, deadline: ContinuousClock.Instant
  ) async throws {
    guard let link = link else { throw Failure.failed }
    // The grid may change while this write waits behind another. Recheck it at
    // handoff and retry with the latest measurement instead of opening a stale
    // size; no packet is handed off when the recheck refuses.
    for _ in 0..<3 {
      guard let size = currentGrid(),
        HomeTerminalFrame.validSize(columns: size.cols, rows: size.rows),
        let payload = HomeTerminalFrame(id: attachment, command: .open(columns: size.cols, rows: size.rows))
          .encoded()
      else { throw Failure.failed }
      var gridChanged = false
      do {
        try await link.send(kind: .terminalSession, payload: payload, commit: { [weak self] write in
          guard let self else { return false }
          return self.handoff(
            epoch: epoch, deadline: deadline,
            recheck: {
              guard self.link === link, self.attachment == attachment, !self.openSent,
                !self.opened
              else { return false }
              guard let latest = self.currentGrid(), latest == size else {
                gridChanged = true
                return false
              }
              return true
            },
            write: {
              write()
              self.openSent = true
              self.lastSentGrid = size
            })
        })
        return
      } catch {
        guard gridChanged, self.epoch == epoch, !finished else { throw Failure.failed }
      }
    }
    throw Failure.failed
  }

  private func pumpWrites() {
    guard writer == nil, !finished else { return }
    writer = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.drainWrites()
    }
  }

  private func drainWrites() async {
    defer { writer = nil }
    // Consecutive input frames since the last resize frame. A pending resize
    // is served after at most maxInputsBeforeResize of them, so sustained
    // input cannot leave the Mac on obsolete dimensions; with no input
    // queued the resize goes on the next frame. Input chunks keep FIFO order.
    var inputsSinceResize = 0
    while !finished, opened, let link = link, let attachment = attachment {
      // A suspension pauses user input; a VT reply at the head is protocol
      // traffic for the same attachment and still goes out. The resumed writer
      // drains what is left.
      let fence = inputFence.snapshot()
      guard fence.active || pendingInput.first?.isReply == true else { return }
      let frame: HomeTerminalFrame
      let resize: HomeTerminalGrid?
      let inputGenerationAtSend: UInt64?
      let isReply: Bool
      var pasteMark: HomeTerminalPendingInput.Entry.PasteMark = .none
      if fence.active, HomeTerminalWriteInterleave.servesResize(
        hasInput: !pendingInput.isEmpty, hasResize: pendingResize != nil,
        inputsSinceResize: inputsSinceResize), let next = pendingResize
      {
        pendingResize = nil
        inFlightResize = next
        frame = HomeTerminalFrame(id: attachment, command: .resize(columns: next.cols, rows: next.rows))
        resize = next
        inputGenerationAtSend = nil
        isReply = false
        inputsSinceResize = 0
      } else if let entry = pendingInput.popFirst() {
        frame = HomeTerminalFrame(id: attachment, command: .input(entry.bytes))
        resize = nil
        isReply = entry.isReply
        pasteMark = entry.paste
        inputGenerationAtSend = isReply ? nil : fence.generation
        inputsSinceResize += 1
      } else if fence.active, let next = pendingResize {
        pendingResize = nil
        inFlightResize = next
        frame = HomeTerminalFrame(id: attachment, command: .resize(columns: next.cols, rows: next.rows))
        resize = next
        inputGenerationAtSend = nil
        isReply = false
        inputsSinceResize = 0
      } else {
        return
      }
      guard let payload = frame.encoded() else { end(.failed); return }
      let epoch = self.epoch
      do {
        try await link.send(kind: .terminalSession, payload: payload, commit: { [weak self] write in
          guard let self else { return false }
          return self.handoff(
            epoch: epoch,
            requiresForeground: !isReply,
            recheck: {
              guard self.link === link, self.opened, self.attachment == attachment else {
                return false
              }
              guard !isReply, let inputGenerationAtSend else { return true }
              return self.inputFence.allows(inputGenerationAtSend)
            },
            write: {
              write()
              if let sent = resize {
                self.lastSentGrid = sent
                self.inFlightResize = nil
              }
              // Marked with the write itself, before any later suspension can
              // mistake a committed closer for a dropped one. The tracker
              // follows the wire: a paste queued behind another opens only
              // when its own opener commits.
              switch pasteMark {
              case .none:
                break
              case .opener:
                self.pasteTracker.began()
                self.pasteTracker.frameSent(closesPaste: false)
              case .frame:
                self.pasteTracker.frameSent(closesPaste: false)
              case .closer:
                self.pasteTracker.frameSent(closesPaste: true)
              case .whole:
                self.pasteTracker.began()
                self.pasteTracker.frameSent(closesPaste: true)
              }
            })
        })
      } catch {
        if !isReply, let inputGenerationAtSend, !inputFence.allows(inputGenerationAtSend) {
          // The input episode ended (or was replaced) while this chunk waited:
          // drop it, never replay it across a resume, and keep the attachment.
          inputsSinceResize = max(inputsSinceResize - 1, 0)
          continue
        }
        if isReply, !isAttached() {
          // An owned dialog or a leaving scene briefly detached the window:
          // the reply stays queued for the next resume instead of ending it.
          return
        }
        if !inputFence.snapshot().active, let resize, inFlightResize == resize {
          // Nothing was committed; the resize waits for the resumed writer.
          pendingResize = resize
          inFlightResize = nil
          return
        }
        end(.failed)
        return
      }
    }
    if !opened {
      pendingInput.removeAll()
      pendingResize = nil
      inFlightResize = nil
    }
  }
}
