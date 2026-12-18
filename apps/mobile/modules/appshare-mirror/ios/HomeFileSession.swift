import CoreFoundation
import Foundation
import os
import UIKit
import UniformTypeIdentifiers

/// One row of the send list, as the screen sees it.
struct HomeFilesItem: Equatable {
  let id: String
  let name: String
  let bytes: UInt64
  var state: HomeFilesItemState
  var sentBytes: UInt64 = 0
  var savedName: String?
  var reason: HomeFilesItemReason?

  init(record: HomeFileRecord) {
    id = record.id
    name = record.name
    bytes = record.bytes
    state = .ready
  }

  init(id: String, name: String, bytes: UInt64, state: HomeFilesItemState) {
    self.id = id
    self.name = name
    self.bytes = bytes
    self.state = state
  }
}

/// The full event snapshot; progress is throttled, state changes are not.
struct HomeFilesSnapshot: Equatable {
  var link: HomeFilesLink = .connecting
  var sending = false
  var stop: HomeFilesStop?
  var folder: String?
  var items: [HomeFilesItem] = []
}

/// Deadlines, shortenable in the probe.
struct HomeFilesTiming {
  var notAllowedHint: TimeInterval = HomeFilesLimits.notAllowedHint
  var supportDeadline: TimeInterval = HomeFilesLimits.supportDeadline
  var offerSpacing: TimeInterval = HomeFilesLimits.offerSpacing
  var acceptDeadline: TimeInterval = 30
  var idleTimeout: TimeInterval = HomeFilesLimits.transferIdleTimeout
  var tick: TimeInterval = 1
  var progressInterval: TimeInterval = 0.25
}

/// The exact-owner guard the session writes through. Production binds it to
/// `HomeFilesAdmission` in the module layer; the probe leaves it open.
struct HomeFilesAuthority {
  let isCurrent: () -> Bool
  let whileActive: (() -> Bool) -> Bool
  /// Takes the module's current admission for this exact run again: leaving
  /// the app ends it, and only a fresh one lets the next tap dial.
  var renew: () -> Bool = { true }

  static let open = HomeFilesAuthority(isCurrent: { true }, whileActive: { $0() })
}

/// The link's current generation, readable from the dial's `@Sendable` checks
/// without hopping actors. A finished owner stays finished.
final class HomeFilesOwner: @unchecked Sendable {
  private struct State {
    var epoch = 0
    var active = false
    var selection: MirrorHomeSelection?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let authority: HomeFilesAuthority

  init(authority: HomeFilesAuthority) {
    self.authority = authority
  }

  func begin() -> Int {
    state.withLock {
      $0.epoch += 1
      $0.active = true
      $0.selection = nil
      return $0.epoch
    }
  }

  func setSelection(_ selection: MirrorHomeSelection) {
    state.withLock { $0.selection = selection }
  }

  func isCurrentWithoutAdmission(_ epoch: Int) -> Bool {
    let snapshot = state.withLock { (epoch: $0.epoch, active: $0.active, selection: $0.selection) }
    guard snapshot.epoch == epoch, snapshot.active else { return false }
    return snapshot.selection?.current() != false
  }

  func isCurrent(_ epoch: Int) -> Bool {
    guard isCurrentWithoutAdmission(epoch) else { return false }
    return authority.isCurrent()
  }

  func finish() {
    state.withLock {
      $0.active = false
      $0.epoch += 1
      $0.selection = nil
    }
  }
}

/// One dedicated, non-resumable files link. It reuses the pinned Home dial and
/// the live transport's framing with its own exact Hello, its own minimal list
/// answer and its own kind 209 sender. It never carries a picture, a window
/// grant or input: the Mac classifies the Hello as files-only, and this side
/// sends nothing but upload frames, pings and a goodbye.
@MainActor
final class HomeFileSession {
  private enum Outcome {
    case next
    case stop(HomeFilesStop)
  }

  private enum Failure: Error {
    case unavailable, closed, failed
  }

  private let ownerToken: String
  private let ownerNumber: Int
  private let picks: HomeFilePickStore
  private let onSnapshot: (HomeFilesSnapshot) -> Void
  private let select: (String, String) async throws -> MirrorHomeSelection
  private let dial: MirrorLocalDialer
  private let helloValues: () throws -> (version: String, build: String, device: String)
  private let available: () -> Bool
  /// False only in the background: an inactive app (Control Centre, a call
  /// banner) may still write.
  private let isAppActive: () -> Bool
  private let setIdleTimerDisabled: (Bool) -> Void
  private let now: () -> TimeInterval
  private let timing: HomeFilesTiming
  private let authority: HomeFilesAuthority

  private let owner: HomeFilesOwner
  private var epoch = 0
  private var task: Task<Void, Never>?
  private var link: (any MirrorLink)?
  private var target: (macId: String, revision: String)?
  private var closedByOwner = false
  private var idleTimerDisabled = false
  private var unwatch: (@Sendable () -> Void)?
  private var finished = false
  private var snapshot = HomeFilesSnapshot()
  private var grant: UUID?
  private var watch = HomeFilesLinkWatch()
  private var queued: [String] = []
  private var sender: HomeFilesSender?
  private var activeItem: String?
  private var changeWaiter: CheckedContinuation<Void, Never>?
  /// A Stop belongs to the batch that was current when it was pressed; a new
  /// Send starts a new batch and the old stop can never clear its queue.
  private var stopRequested: (batch: Int, reason: HomeFilesStop)?
  private var batch = 0
  private var runToken = 0
  private var linkLost = false
  private var grantEnded = false
  /// Why the grant ended, remembered: the Mac may unlock again before the
  /// stop is read, and the reason must not turn into "not allowed".
  private var grantEndedReason: HomeFilesStop = .notAllowed
  private var timedOut = false
  private var lastOfferAt = -Double.infinity
  private var lastPublishAt = -Double.infinity
  private var publishTask: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var writeTask: Task<Void, Error>?
  private var hashCancelled: OSAllocatedUnfairLock<Bool>?
  private var lastList: HomeFilesList?
  private var listRecheck: Task<Void, Never>?
  /// The next queued file, read ahead while the current one is still going.
  private var prepareTask: Task<Void, Never>?
  private var prepareToken: UUID?
  private var prepareTarget: String?
  private var prepareCancelled: OSAllocatedUnfairLock<Bool>?
  /// Digests already read, by id. One read runs at a time; a finished digest
  /// is kept across a stop, so a retry never reads the whole file again.
  private var digests: [String: Result<String, HomeFilesItemReason>] = [:]

  init(
    owner: Int, picks: HomeFilePickStore, authority: HomeFilesAuthority,
    select: @escaping (String, String) async throws -> MirrorHomeSelection,
    dial: @escaping MirrorLocalDialer,
    helloValues: @escaping () throws -> (version: String, build: String, device: String),
    available: @escaping () -> Bool,
    isAppActive: @escaping () -> Bool = {
      UIApplication.shared.applicationState != .background
    },
    setIdleTimerDisabled: @escaping (Bool) -> Void = {
      UIApplication.shared.isIdleTimerDisabled = $0
    },
    now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    timing: HomeFilesTiming = HomeFilesTiming(),
    onSnapshot: @escaping (HomeFilesSnapshot) -> Void
  ) {
    ownerNumber = owner
    ownerToken = String(owner)
    self.picks = picks
    self.authority = authority
    self.select = select
    self.dial = dial
    self.helloValues = helloValues
    self.available = available
    self.isAppActive = isAppActive
    self.setIdleTimerDisabled = setIdleTimerDisabled
    self.now = now
    self.timing = timing
    self.onSnapshot = onSnapshot
    self.owner = HomeFilesOwner(authority: authority)
  }

  var isLive: Bool { task != nil && !finished }
  var snapshotValue: HomeFilesSnapshot { snapshot }

  // MARK: - Lifecycle

  /// Starts one link. A second call while one is live is refused.
  func start(macId: String, revision: String) {
    guard !isLive else { return }
    target = (macId, revision)
    finished = false
    linkLost = false
    grantEnded = false
    timedOut = false
    // A background stop may still be waiting to be read: a return must not
    // swallow it, or the screen loses its Send Remaining sentence.
    let pendingBackground = stopRequested.map { $0.reason == .background && $0.batch == batch } ?? false
    let keptBackground = snapshot.stop == .background || pendingBackground
    if !pendingBackground { stopRequested = nil }
    grant = nil
    watch.reset()
    lastList = nil
    listRecheck?.cancel()
    listRecheck = nil
    snapshot.link = .connecting
    // A return reconnects, but the reason sending stopped (leaving the app)
    // stays until the person sends again.
    if keptBackground { snapshot.stop = .background } else { snapshot.stop = nil }
    setSending(false)
    syncItems()
    publish(force: true)
    epoch = owner.begin()
    let epoch = self.epoch
    startWatchdog()
    runToken += 1
    let token = runToken
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.run(macId: macId, revision: revision, epoch: epoch)
      self.runEnded(token)
    }
  }

  /// Reconnects after a lost link with the same owner, list and picks.
  func reopen(macId: String, revision: String) {
    // Always answer the tap: while a hash or a retry still holds the old run,
    // the screen must see something rather than stay silent.
    publish(force: true)
    guard !isLive else { return }
    start(macId: macId, revision: revision)
  }

  /// Stops the batch but keeps the link and the list.
  func stop() {
    guard !finished else { return }
    setIdle(false)
    stopRequested = (batch, .cancelled)
    hashCancelled?.withLock { $0 = true }
    cancelPrepare()
    writeTask?.cancel()
    signal()
  }

  /// Backgrounding stops sending; the list stays for a return.
  func background() {
    guard !finished else { return }
    setIdle(false)
    stopRequested = (batch, .background)
    hashCancelled?.withLock { $0 = true }
    cancelPrepare()
    writeTask?.cancel()
    signal()
  }

  func close() {
    guard !finished else { return }
    finished = true
    closedByOwner = true
    setIdle(false)
    owner.finish()
    unwatch?()
    unwatch = nil
    task?.cancel()
    task = nil
    writeTask?.cancel()
    writeTask = nil
    watchdog?.cancel()
    watchdog = nil
    listRecheck?.cancel()
    listRecheck = nil
    publishTask?.cancel()
    publishTask = nil
    hashCancelled?.withLock { $0 = true }
    cancelPrepare()
    digests.removeAll()
    signal()
    setSending(false)
    snapshot.link = .closed
    publish(force: true)
    let owned = link
    link = nil
    guard let owned else { return }
    Task { @MainActor in await owned.close() }
  }

  /// A new tap re-opens a batch stopped by Stop or a refusal. One id appears
  /// once, and an id already in flight or queued is not added again.
  func send(_ ids: [String]) {
    guard !closedByOwner else { return }
    let known = Set(picks.records().map(\.id))
    var seen = Set(queued)
    if let activeItem { seen.insert(activeItem) }
    let fresh = ids.filter { known.contains($0) && seen.insert($0).inserted }
    guard !fresh.isEmpty else { return }
    batch += 1
    snapshot.stop = nil
    grantEnded = false
    // No live link (lost, left, or a failed connect): this tap reconnects
    // once by itself, and the queued picks go out when a grant arrives. A
    // dial that fails is not retried until the person taps again.
    if !isLive, target != nil {
      // Leaving the app ended the admission; this tap is the person asking
      // again, so take the current one before dialing. Without it the run
      // starts against a dead admission and can never connect.
      guard authority.renew() else {
        snapshot.link = .closed
        publish(force: true)
        return
      }
    }
    queued.append(contentsOf: fresh)
    if !isLive, let target {
      reopen(macId: target.macId, revision: target.revision)
    } else {
      signal()
      prepareNext()
    }
  }

  func remove(_ id: String) {
    guard activeItem != id else { return }
    if prepareTarget == id { cancelPrepare() }
    digests[id] = nil
    picks.remove(id)
    snapshot.items.removeAll { $0.id == id }
    publish(force: true)
  }

  /// The picker added or refused items: show the new list now.
  func picked() {
    syncItems()
    publish(force: true)
  }

  // MARK: - Run

  private func run(macId: String, revision: String, epoch: Int) async {
    do {
      try check(epoch)
      guard available() else { throw Failure.unavailable }
      let selection = try await select(macId, revision)
      try check(epoch)
      guard selection.savedWiFi() else { throw Failure.unavailable }
      owner.setSelection(selection)
      guard let unwatch = selection.observe({ [weak self] in
        Task { @MainActor in self?.linkEnded(epoch: epoch) }
      }) else { throw Failure.unavailable }
      self.unwatch = unwatch
      let identity = try helloValues()
      guard !identity.version.isEmpty, !identity.build.isEmpty, !identity.device.isEmpty else {
        throw Failure.unavailable
      }
      let hello = HomeFilesHello(
        appVersion: identity.version, build: identity.build, device: identity.device)
      let transport = MirrorLiveTransport(
        dial: dial, hello: MirrorNegotiatedHello(), helloData: try hello.encoded(),
        isCurrentOwner: { [weak self] candidate in
          guard let self else { return false }
          return candidate == epoch && self.owner.isCurrent(candidate)
        },
        filesMode: true,
        openTimeout: .seconds(15), writeTimeout: .seconds(30),
        livenessTiming: .init(floor: 30))
      let link = try await transport.open(
        macId: macId, selection: selection, owner: epoch,
        helloCommit: { [weak self] write in
          guard let self else { return false }
          return self.handoff(epoch: epoch) { write() }
        },
        onMessage: { [weak self] inbound in self?.receive(inbound, epoch: epoch) },
        onClose: { [weak self] _ in self?.linkEnded(epoch: epoch) })
      try check(epoch)
      self.link = link
      await drain(epoch: epoch)
    } catch let failure as Failure {
      finish(failure)
    } catch let error as MirrorModuleError {
      switch error {
      case .homeRouteUnavailable, .homeRouteAmbiguous, .homeIdentityUnavailable,
        .homePinMismatch, .homeProtocolMismatch, .notOffered:
        finish(.unavailable)
      case .timeout:
        finish(.failed)
      default:
        finish(.closed)
      }
    } catch is CancellationError {
      finish(.closed)
    } catch {
      finish(.unavailable)
    }
  }

  private func runEnded(_ token: Int) {
    guard token == runToken else { return }
    task = nil
    watchdog?.cancel()
    watchdog = nil
    setIdle(false)
    // The run is over, so its link must be too: an ended admission may not
    // leave a socket pinging behind the next link.
    unwatch?()
    unwatch = nil
    if !finished, snapshot.link != .closed {
      snapshot.link = .closed
      publish(force: true)
    }
    let owned = link
    link = nil
    guard let owned else { return }
    Task { @MainActor in await owned.close() }
  }

  private func finish(_ failure: Failure) {
    guard !finished else { return }
    finished = true
    owner.finish()
    setIdle(false)
    unwatch?()
    unwatch = nil
    watchdog?.cancel()
    watchdog = nil
    setSending(false)
    cancelPrepare()
    // A failed dial must not leave its ids queued: the next Send would treat
    // them as already in flight and return without an event or a dial.
    queued.removeAll()
    switch failure {
    case .unavailable: snapshot.link = .unreachable
    case .closed, .failed: snapshot.link = .closed
    }
    publish(force: true)
    let owned = link
    link = nil
    guard let owned else { return }
    Task { @MainActor in await owned.close() }
  }

  private func check(_ epoch: Int) throws {
    guard self.epoch == epoch, owner.isCurrent(epoch), isAppActive() else {
      throw Failure.closed
    }
  }

  private func handoff(epoch: Int, write: () -> Void) -> Bool {
    // No app-state check here: an inactive app may still write, and a real
    // background ends the module admission, which the authority below refuses.
    guard self.epoch == epoch, !finished else { return false }
    return authority.whileActive {
      guard !self.finished, self.owner.isCurrentWithoutAdmission(epoch) else { return false }
      write()
      return true
    }
  }

  private func commit(epoch: Int) -> MirrorWriteCommit {
    { [weak self] write in
      guard let self else { return false }
      return self.handoff(epoch: epoch, write: write)
    }
  }

  // MARK: - Inbound

  private func receive(_ inbound: MirrorInbound, epoch: Int) {
    guard !finished, inbound.owner == epoch else { return }
    switch inbound.kind {
    case .windowList: receiveList(inbound.payload)
    case .fileTransfer: receiveUpload(inbound.payload)
    case .goodbye: break
    default: break
    }
  }

  private func receiveList(_ payload: Data) {
    guard let list = HomeFilesList.parse(payload) else { return }
    lastList = list
    applyList(list)
  }

  /// Interprets a list and, while the answer is still open, re-checks it at
  /// the exact deadline: the Mac does not resend a list just because time passed.
  private func applyList(_ list: HomeFilesList) {
    listRecheck?.cancel()
    listRecheck = nil
    switch watch.observe(
      list, at: now(), notAllowedHint: timing.notAllowedHint,
      supportDeadline: timing.supportDeadline)
    {
    case .waiting:
      if let delay = watch.nextCheck(
        after: now(), notAllowedHint: timing.notAllowedHint,
        supportDeadline: timing.supportDeadline), delay > 0
      {
        listRecheck = Task { @MainActor [weak self] in
          try? await Task.sleep(for: .seconds(delay))
          guard let self, !Task.isCancelled, let list = self.lastList else { return }
          self.applyList(list)
        }
      }
    case .locked:
      grant = nil
      snapshot.link = .locked
      publish(force: true)
      signal()
    case .notAllowed:
      snapshot.link = .notAllowed
      publish(force: true)
    case .outdated:
      snapshot.link = .outdated
      publish(force: true)
    case .ready(let id):
      grant = id
      snapshot.link = .ready
      publish(force: true)
      signal()
    case .grantLost:
      grant = nil
      if snapshot.link == .ready {
        grantEnded = true
        grantEndedReason = list.isLocked ? .locked : .notAllowed
      }
      snapshot.link = list.isLocked ? .locked : .notAllowed
      publish(force: true)
      signal()
    case .grantChanged(let id):
      grant = id
      grantEnded = true
      grantEndedReason = .notAllowed
      snapshot.link = .ready
      publish(force: true)
      signal()
    }
  }

  private func receiveUpload(_ payload: Data) {
    guard let frame = HomeFilesInbound.parse(payload) else { return }
    switch frame {
    case .accept(let accept):
      guard var sender, sender.id == accept.id, sender.onAccept(accept, now: now()) else { return }
      self.sender = sender
    case .ack(let ack):
      guard var sender, sender.id == ack.id, ack.received > sender.ackedOffset,
        sender.onAck(ack, now: now())
      else { return }
      self.sender = sender
      if let id = activeItem {
        update(id, publishNow: false) { $0.sentBytes = ack.received }
      }
      publish()
    case .complete(let receipt):
      guard var sender, sender.id == receipt.id, sender.onComplete(receipt, now: now()) else {
        return
      }
      self.sender = sender
      if let id = activeItem {
        update(id) {
          $0.state = .sent
          $0.sentBytes = $0.bytes
          $0.savedName = receipt.savedName
          $0.reason = nil
        }
        snapshot.folder = receipt.savedFolder
        picks.remove(id)
        digests[id] = nil
      }
      publish(force: true)
    case .cancel(let cancel):
      guard var sender, sender.id == cancel.id, sender.onCancel(cancel) else { return }
      self.sender = sender
    }
    signal()
  }

  private func linkEnded(epoch: Int) {
    // The callback of an old socket can arrive after a new run began: only
    // the current link may end the current run.
    guard !finished, epoch == self.epoch else { return }
    linkLost = true
    hashCancelled?.withLock { $0 = true }
    cancelPrepare()
    snapshot.link = .closed
    publish(force: true)
    signal()
  }

  // MARK: - Sending

  private func drain(epoch: Int) async {
    while !finished {
      if linkLost {
        finishBatch(endedReason())
        return
      }
      if let pending = stopRequested {
        stopRequested = nil
        // A Stop belongs to the batch that was current when it was pressed.
        // An older one never clears the queue a newer Send started.
        guard pending.batch == batch else { continue }
        queued.removeAll()
        sender = nil
        activeItem = nil
        setSending(false)
        snapshot.stop = pending.reason
        publish(force: true)
        await waitForChange()
        continue
      }
      guard !queued.isEmpty else {
        if snapshot.sending { setSending(false); publish(force: true) }
        await waitForChange()
        continue
      }
      guard grantEnded == false, grant != nil, snapshot.link == .ready,
        let id = queued.first
      else {
        if !queued.isEmpty {
          // A tap that cannot start now must say why, not wait in silence.
          // Only a lock is refused: a not-allowed hint can still turn into a
          // late grant, which the queue must keep waiting for.
          if snapshot.link == .locked {
            refuseQueued(.locked)
            continue
          }
          // A new grant between two files is usable: do not make the person
          // tap again for it.
          if grantEnded, grant != nil {
            grantEnded = false
            continue
          }
        }
        await waitForChange()
        continue
      }
      setSending(true)
      publish(force: true)
      let currentBatch = batch
      let outcome = await sendOne(id, epoch: epoch)
      if queued.first == id { queued.removeFirst() }
      // A new Send while this one was finishing owns the queue now: its stop
      // and its items are never overwritten by the batch it replaced.
      guard batch == currentBatch else { continue }
      switch outcome {
      case .next:
        continue
      case .stop(let reason):
        queued.removeAll()
        cancelPrepare()
        setSending(false)
        snapshot.stop = reason
        publish(force: true)
        if reason == .lost { return }
      }
    }
  }

  /// The reason an ended link leaves on the screen: a stop the person already
  /// gave for this batch wins over the lost connection.
  private func endedReason() -> HomeFilesStop {
    if let pending = stopRequested {
      stopRequested = nil
      if pending.batch == batch { return pending.reason }
    }
    return snapshot.stop ?? .lost
  }

  private func finishBatch(_ reason: HomeFilesStop) {
    if let id = activeItem, sender?.phase != .completed {
      if let sender {
        if sender.lastPieceMayHaveLeft {
          update(id) { $0.state = .unconfirmed; $0.reason = nil }
        } else {
          update(id) { $0.state = .failed; $0.reason = .noAnswer }
        }
      } else {
        // Nothing was offered for it yet (a hash or a retry wait): it can be sent again.
        update(id) { $0.state = .ready; $0.sentBytes = 0 }
      }
    }
    sender = nil
    activeItem = nil
    queued.removeAll()
    cancelPrepare()
    setSending(false)
    snapshot.stop = reason
    publish(force: true)
  }

  /// Ends a queue that cannot start now with the Mac's own reason, so the
  /// screen says why instead of waiting in silence.
  private func refuseQueued(_ reason: HomeFilesStop) {
    queued.removeAll()
    cancelPrepare()
    setSending(false)
    snapshot.stop = reason
    publish(force: true)
  }

  private func sendOne(_ id: String, epoch: Int) async -> Outcome {
    guard let record = picks.records().first(where: { $0.id == id }) else {
      update(id) { $0.state = .failed; $0.reason = .unreadable }
      return .next
    }
    update(id) {
      $0.state = .preparing
      $0.reason = nil
      $0.savedName = nil
      $0.sentBytes = 0
    }
    publish(force: true)
    // The item in hand even before an offer exists: a lost link while it is
    // hashed or waiting to retry must return it to ready, not strand the row.
    activeItem = id
    let hashed: Result<String, HomeFilesItemReason>?
    if let ready = await preparedDigest(id) {
      hashed = ready
    } else if finished || linkLost || stopRequested != nil {
      // The read-ahead was cancelled by a stop or a lost link: do not read
      // the whole file again only to throw the result away.
      update(id) { $0.state = .ready }
      publish(force: true)
      activeItem = nil
      return .next
    } else {
      let picks = self.picks
      let cancelled = OSAllocatedUnfairLock(initialState: false)
      hashCancelled = cancelled
      hashed = await Task.detached(priority: .utility) {
        picks.hash(id, cancel: { cancelled.withLock { $0 } })
      }.value
      hashCancelled = nil
    }
    // Kept even past a stop, so a retry never reads the whole file again.
    if let hashed { digests[id] = hashed }
    guard !finished, stopRequested == nil else {
      update(id) { $0.state = .ready }
      publish(force: true)
      activeItem = nil
      return .next
    }
    guard let hashed else {
      update(id) { $0.state = .ready }
      publish(force: true)
      activeItem = nil
      return .next
    }
    // The next file is read while this one goes, so its offer can leave the
    // moment the Mac is free: the Mac waits only 2.5 s between files.
    prepareNext()
    switch hashed {
    case .failure(let reason):
      update(id) { $0.state = .failed; $0.reason = reason }
      publish(force: true)
      activeItem = nil
      return .next
    case .success(let digest):
      var attempt = 0
      offerLoop: while true {
        attempt += 1
        activeItem = id
        // A timeout belongs to one offer: a leftover flag would fail the
        // next file the moment it starts.
        timedOut = false
        if finished || linkLost {
          let reason = linkLost ? endedReason() : HomeFilesStop.lost
          finishBatch(reason)
          return .stop(reason)
        }
        if grantEnded {
          update(id) { $0.state = .ready; $0.sentBytes = 0 }
          activeItem = nil
          return .stop(grantEndedReason)
        }
        guard stopRequested == nil, let grant, snapshot.link == .ready else {
          update(id) { $0.state = .ready; $0.sentBytes = 0 }
          activeItem = nil
          return .next
        }
        let mime = HomeFilesWire.sanitizeMimeType(
          UTType(filenameExtension: (record.name as NSString).pathExtension)?.preferredMIMEType)
        let offer = HomeFilesOffer(
          id: UUID().uuidString.lowercased(), name: record.name, size: record.bytes,
          sha256: digest, mimeType: mime, uploadGrant: grant)
        guard let next = HomeFilesSender(offer: offer, now: now()) else {
          update(id) { $0.state = .failed; $0.reason = .refused }
          activeItem = nil
          return .next
        }
        sender = next
        update(id) { $0.state = .sending; $0.sentBytes = 0 }
        publish(force: true)
        let wait = max(0, timing.offerSpacing - (now() - lastOfferAt))
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        if grantEnded {
          // The lock or the permission went during the wait: this is a stop
          // with a reason, never a silent "next" that leaves the batch
          // sending for ever.
          sender = nil
          activeItem = nil
          update(id) { $0.state = .ready; $0.sentBytes = 0 }
          return .stop(grantEndedReason)
        }
        guard !finished, stopRequested == nil, !linkLost, self.grant == grant,
          let link, let payload = HomeFilesOutbound.offer(offer).encoded()
        else {
          sender = nil
          activeItem = nil
          update(id) { $0.state = .ready }
          return .next
        }
        lastOfferAt = now()
        // An empty file is complete when its offer is written: a Stop or a
        // failed write after this leaves it unconfirmed, never ready to resend.
        if offer.size == 0 { markUnconfirmed(id) }
        do {
          try await write(kind: .fileTransfer, payload: payload, epoch: epoch)
        } catch {
          // A receipt already saved it: a Stop or a failed write right after
          // must never hide that sent row.
          if sender?.phase == .completed {
            sender = nil
            activeItem = nil
            return .next
          }
          if finished { return .stop(.cancelled) }
          if let pending = stopRequested {
            stopRequested = nil
            update(id) { item in
              if self.sender?.lastPieceMayHaveLeft == true {
                item.state = .unconfirmed
                item.reason = nil
              } else {
                item.state = .ready
                item.sentBytes = 0
              }
            }
            sender = nil
            activeItem = nil
            if pending.batch == batch { queued.removeAll() }
            return .stop(pending.reason)
          }
          finishBatch(.lost)
          return .stop(.lost)
        }

        while true {
          // A receipt already saved and removed the pick: a Stop, a lock or a
          // lost link landing right after it must never hide that sent row.
          if sender?.phase == .completed {
            sender = nil
            activeItem = nil
            return .next
          }
          if finished || linkLost {
            let reason = linkLost ? endedReason() : HomeFilesStop.lost
            finishBatch(reason)
            return .stop(reason)
          }
          if let pending = stopRequested {
            stopRequested = nil
            await cancelActive(reason: "cancelled", epoch: epoch)
            update(id) { item in
              if self.sender?.lastPieceMayHaveLeft == true {
                item.state = .unconfirmed
                item.reason = nil
              } else {
                item.state = .ready
                item.sentBytes = 0
              }
            }
            sender = nil
            activeItem = nil
            // A Stop for the current batch also ends the files queued after it.
            if pending.batch == batch { queued.removeAll() }
            return .stop(pending.reason)
          }
          if grantEnded {
            await cancelActive(reason: "unconsented", epoch: epoch)
            let reason = grantEndedReason
            update(id) { item in
              if self.sender?.lastPieceMayHaveLeft == true {
                item.state = .unconfirmed
                item.reason = nil
              } else {
                item.state = .failed
                item.reason = .refused
              }
            }
            sender = nil
            activeItem = nil
            return .stop(reason)
          }
          if timedOut {
            timedOut = false
            let timedSender = self.sender
            // A receipt is the only proof for an item whose last piece may
            // have left; for size 0 the offer itself was everything.
            if timedSender?.lastPieceMayHaveLeft != true {
              // No piece left: the item ends and the next one may start.
              await cancelActive(reason: "timeout", epoch: epoch)
              update(id) { $0.state = .failed; $0.reason = .noAnswer }
              self.sender = nil
              activeItem = nil
              return .next
            }
            await cancelActive(reason: "timeout", epoch: epoch)
            update(id) { item in
              item.state = .unconfirmed
              item.reason = nil
            }
            self.sender = nil
            activeItem = nil
            return .stop(.lost)
          }
          guard let current = self.sender else { return .next }
          switch current.phase {
          case .completed:
            sender = nil
            activeItem = nil
            return .next
          case .cancelled(let reason):
            let effect = HomeFilesRefusal.decide(reason)
            switch effect {
            case .retryOffer:
              sender = nil
              guard attempt < 3 else {
                update(id) { $0.state = .failed; $0.reason = .refused }
                activeItem = nil
                return .stop(.rateLimited)
              }
              // activeItem stays: a lost link during this wait returns it to ready.
              try? await Task.sleep(for: .seconds(1))
              continue offerLoop
            case .item(let why):
              update(id) { $0.state = .failed; $0.reason = why }
              sender = nil
              activeItem = nil
              return .next
            case .stop(let why):
              update(id) { item in
                if current.lastPieceMayHaveLeft {
                  item.state = .unconfirmed
                  item.reason = nil
                } else {
                  item.state = .failed
                  item.reason = .refused
                }
              }
              sender = nil
              activeItem = nil
              return .stop(why)
            }
          case .offered, .sending:
            if let range = current.nextChunkRange() {
              guard let data = picks.read(
                id, offset: range.lowerBound, length: Int(range.count))
              else {
                await cancelActive(reason: "hashMismatch", epoch: epoch)
                update(id) { item in
                  if current.lastPieceMayHaveLeft {
                    item.state = .unconfirmed
                    item.reason = nil
                  } else {
                    item.state = .failed
                    item.reason = .changed
                  }
                }
                sender = nil
                activeItem = nil
                return .next
              }
              // The last piece leaves only after one more identity check.
              if UInt64(data.count) == record.bytes - range.lowerBound,
                !picks.identityHolds(id)
              {
                await cancelActive(reason: "hashMismatch", epoch: epoch)
                update(id) { $0.state = .failed; $0.reason = .changed }
                sender = nil
                activeItem = nil
                return .next
              }
              guard let payload = HomeFilesOutbound.chunk(
                HomeFilesChunk(id: offer.id, offset: range.lowerBound, data: data)).encoded()
              else {
                update(id) { $0.state = .failed; $0.reason = .changed }
                sender = nil
                activeItem = nil
                return .next
              }
              // The piece counts as sent before its write: the bytes can leave
              // even when the write is later cancelled or fails, and a fast
              // ack or receipt may arrive before the write returns. The item
              // stays unconfirmed until the Mac's receipt.
              guard self.sender?.noteChunkSent(endOffset: range.upperBound, now: now()) == true else {
                update(id) { $0.state = .failed; $0.reason = .changed }
                sender = nil
                activeItem = nil
                return .next
              }
              if self.sender?.lastPieceMayHaveLeft == true { markUnconfirmed(id) }
              do {
                try await write(kind: .fileTransfer, payload: payload, epoch: epoch)
              } catch {
                // A receipt already saved it: a Stop or a failed write right
                // after must never hide that sent row.
                if sender?.phase == .completed {
                  sender = nil
                  activeItem = nil
                  return .next
                }
                if finished { return .stop(.cancelled) }
                if let pending = stopRequested {
                  stopRequested = nil
                  update(id) { item in
                    if self.sender?.lastPieceMayHaveLeft == true {
                      item.state = .unconfirmed
                      item.reason = nil
                    } else {
                      item.state = .ready
                      item.sentBytes = 0
                    }
                  }
                  sender = nil
                  activeItem = nil
                  if pending.batch == batch { queued.removeAll() }
                  return .stop(pending.reason)
                }
                finishBatch(.lost)
                return .stop(.lost)
              }
              continue
            }
            await waitForChange()
          }
        }
      }
    }
  }

  // MARK: - Reading ahead

  /// Starts reading the next queued file while the current one is still
  /// going. Its digest is then taken instead of recomputed when its turn
  /// comes, so the next offer does not wait on a full read.
  private func prepareNext() {
    guard prepareTask == nil,
      let next = queued.first(where: {
        $0 != activeItem && digests[$0] == nil && picks.contains($0)
      })
    else { return }
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let token = UUID()
    prepareToken = token
    prepareTarget = next
    prepareCancelled = cancelled
    let picks = self.picks
    prepareTask = Task { @MainActor [weak self] in
      let result = await Task.detached(priority: .utility) {
        picks.prepareHash(next, cancel: { cancelled.withLock { $0 } || picks.isClosed })
      }.value
      guard let self, self.prepareToken == token else { return }
      self.prepareTask = nil
      self.prepareToken = nil
      self.prepareTarget = nil
      self.prepareCancelled = nil
      let stopped = Task.isCancelled || cancelled.withLock { $0 }
      if !stopped, let result {
        self.digests[next] = result
      }
      // Start the one after it at once: a small file in front of a large one
      // must not leave the large one's read to start only on its turn.
      if !stopped {
        self.prepareNext()
      }
    }
  }

  private func cancelPrepare() {
    prepareCancelled?.withLock { $0 = true }
    prepareTask?.cancel()
    prepareTask = nil
    prepareToken = nil
    prepareTarget = nil
    prepareCancelled = nil
  }

  /// The digest read ahead for this id; a read still running is waited for,
  /// never thrown away and started over.
  private func preparedDigest(_ id: String) async -> Result<String, HomeFilesItemReason>? {
    if let ready = digests[id] {
      return ready
    }
    guard prepareTarget == id, let task = prepareTask else { return nil }
    await task.value
    return digests[id]
  }

  private func cancelActive(reason: String, epoch: Int) async {
    guard let sender, let link,
      let payload = HomeFilesOutbound.cancel(HomeFilesCancel(id: sender.id, reason: reason)).encoded()
    else { return }
    try? await link.send(kind: .fileTransfer, payload: payload, commit: commit(epoch: epoch))
  }

  private func markUnconfirmed(_ id: String) {
    update(id) {
      if $0.state == .sending {
        $0.state = .unconfirmed
      }
    }
    publish(force: true)
  }

  private func write(kind: MirrorWireKind, payload: Data, epoch: Int) async throws {
    guard let link else { throw Failure.closed }
    let task = Task { @MainActor in
      try await link.send(kind: kind, payload: payload, commit: self.commit(epoch: epoch))
    }
    writeTask = task
    defer { writeTask = nil }
    try await task.value
  }

  // MARK: - Waiting and publishing

  private func startWatchdog() {
    watchdog?.cancel()
    watchdog = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let tick = self.timing.tick
        try? await Task.sleep(for: .seconds(tick))
        guard !Task.isCancelled, !self.finished else { return }
        if !self.authority.isCurrent() {
          self.linkEnded(epoch: self.epoch)
        }
        if let sender = self.sender {
          let at = self.now()
          let noAccept = sender.phase == .offered && at - sender.startedAt >= self.timing.acceptDeadline
          if noAccept || sender.isTimedOut(now: at, idleTimeout: self.timing.idleTimeout) {
            self.timedOut = true
            self.signal()
          }
        }
      }
    }
  }

  private func waitForChange() async {
    if finished { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      changeWaiter?.resume()
      changeWaiter = continuation
    }
  }

  private func signal() {
    guard let waiter = changeWaiter else { return }
    changeWaiter = nil
    waiter.resume()
  }

  /// The one place the sending state changes: the screen sees it, and the
  /// screen is kept awake only while a file is actually going out.
  private func setSending(_ value: Bool) {
    snapshot.sending = value
    setIdle(value)
  }

  private func setIdle(_ disabled: Bool) {
    guard idleTimerDisabled != disabled else { return }
    idleTimerDisabled = disabled
    setIdleTimerDisabled(disabled)
  }

  private func syncItems() {
    let records = picks.records()
    let known = Set(snapshot.items.map(\.id))
    for record in records where !known.contains(record.id) {
      snapshot.items.append(HomeFilesItem(record: record))
    }
    let live = Set(records.map(\.id))
    snapshot.items.removeAll { item in
      !live.contains(item.id) && item.state != .unconfirmed && item.state != .sent
    }
  }

  private func update(
    _ id: String, publishNow: Bool = true, _ change: (inout HomeFilesItem) -> Void
  ) {
    guard let index = snapshot.items.firstIndex(where: { $0.id == id }) else { return }
    change(&snapshot.items[index])
    if publishNow { publish(force: true) }
  }

  /// Progress is throttled to four a second; state changes pass at once.
  private func publish(force: Bool = false) {
    guard !finished || force else { return }
    let at = now()
    if force || at - lastPublishAt >= timing.progressInterval {
      lastPublishAt = at
      publishTask?.cancel()
      publishTask = nil
      onSnapshot(snapshot)
    } else if publishTask == nil {
      let delay = timing.progressInterval - (at - lastPublishAt)
      publishTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(delay))
        guard let self, !Task.isCancelled else { return }
        self.publishTask = nil
        self.lastPublishAt = self.now()
        self.onSnapshot(self.snapshot)
      }
    }
  }
}
