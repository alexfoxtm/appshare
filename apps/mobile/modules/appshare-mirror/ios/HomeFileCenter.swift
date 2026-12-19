import Foundation
import UIKit

/// Owns one files session per owner token and the picks that outlive a lost
/// link. A new `openHomeFiles` after a link loss reconnects the same session;
/// only `closeHomeFiles`, a module end or process death releases the picks.
@MainActor
final class HomeFileCenter {
  private struct Entry {
    let admission: HomeFilesAdmission.Owner
    let lifecycle: MirrorModuleLifecycle.Admission
    let picks: HomeFilePickStore
    let session: HomeFileSession
    let macId: String
    let revision: String
  }

  static let shared = HomeFileCenter()

  private var entries: [String: Entry] = [:]
  /// Picks whose session could not be started (another session took the route
  /// in the gap); the next open for that owner reuses them, close deletes them.
  private var parked: [String: HomeFilePickStore] = [:]
  private let picker = HomeFilesPicker()
  /// The module admission that was current at the last open, tap or return:
  /// the one a renew takes for this exact run.
  private var currentAdmission: MirrorModuleLifecycle.Admission?
  /// Set by the live module; nil while it is replaced.
  var emit: ((Int, HomeFilesSnapshot) -> Void)?

  private init() {}

  func open(
    owner: Int, macId: String, revision: String, reservation: HomeFilesAdmission.Reservation,
    lifecycle: MirrorModuleLifecycle.Admission
  ) {
    currentAdmission = lifecycle
    let token = String(owner)
    if let entry = entries[token] {
      if entry.macId == macId, entry.revision == revision {
        entry.session.reopen(macId: macId, revision: revision)
        return
      }
      // The same owner now means another Mac or pairing revision: end the old
      // link and its admission, keep the picks, and reserve for the new target.
      // The owner is released, not retired: it must be able to reserve again.
      entry.session.close()
      HomeFilesAdmission.shared.release(owner: token)
      entries[token] = nil
      let replacement = HomeFilesAdmission.shared.reserve(
        owner: token, macId: macId, revision: revision, admission: lifecycle)
      begin(
        owner: owner, macId: macId, revision: revision, reservation: replacement,
        picks: entry.picks, lifecycle: lifecycle)
      return
    }
    begin(
      owner: owner, macId: macId, revision: revision, reservation: reservation,
      picks: parked.removeValue(forKey: token) ?? HomeFilePickStore(owner: token),
      lifecycle: lifecycle)
  }

  private func begin(
    owner: Int, macId: String, revision: String, reservation: HomeFilesAdmission.Reservation,
    picks: HomeFilePickStore, lifecycle: MirrorModuleLifecycle.Admission
  ) {
    switch reservation {
    case .reserved(let admitted):
      let session = HomeFileSession(
        owner: owner, picks: picks,
        authority: HomeFilesAuthority(
          isCurrent: {
            HomeFilesAdmission.shared.isActive(
              owner: admitted.owner, generation: admitted.generation)
          },
          whileActive: {
            HomeFilesAdmission.shared.whileActive(
              owner: admitted.owner, generation: admitted.generation, $0)
          },
          renew: { [weak self] in
            self?.renew(owner: admitted.owner, generation: admitted.generation) ?? false
          }),
        select: { macId, revision in
          try await MirrorHomeBinding.select(macId: macId, revision: revision)
        },
        dial: MirrorHomeBinding.dial,
        helloValues: Self.helloValues,
        available: { MirrorSessionStore.shared.home != nil && HomeRouteGate.eligible },
        onSnapshot: { [weak self] snapshot in self?.emit?(owner, snapshot) })
      entries[String(owner)] = Entry(
        admission: admitted, lifecycle: lifecycle, picks: picks, session: session,
        macId: macId, revision: revision)
      session.start(macId: macId, revision: revision)
    case .blockedByMirror:
      parked[String(owner)] = picks
      emit?(owner, Self.snapshot(.blockedByMirror, picks: picks))
    case .blockedByTerminal:
      parked[String(owner)] = picks
      emit?(owner, Self.snapshot(.blockedByTerminal, picks: picks))
    case .blocked:
      parked[String(owner)] = picks
      emit?(owner, Self.snapshot(.closed, picks: picks))
    case .unavailable:
      parked[String(owner)] = picks
      emit?(owner, Self.snapshot(.unreachable, picks: picks))
    }
  }

  /// The picks the person already has, shown even when no link could start.
  private static func snapshot(_ link: HomeFilesLink, picks: HomeFilePickStore) -> HomeFilesSnapshot {
    var snapshot = HomeFilesSnapshot(link: link)
    snapshot.items = picks.records().map(HomeFilesItem.init(record:))
    return snapshot
  }

  /// Returns whether a picker was presented. The completion runs once.
  func pick(
    owner: Int, kind: HomeFilesPicker.Kind, from presenter: UIViewController,
    completion: @escaping (HomeFilesPicker.Outcome) -> Void
  ) -> Bool {
    guard let entry = entries[String(owner)] else { return false }
    let remaining = HomeFilesLimits.maxFiles - entry.picks.count
    return picker.present(
      owner: String(owner), kind: kind, from: presenter, store: entry.picks, remaining: remaining
    ) { [weak session = entry.session] outcome in
      session?.picked()
      completion(outcome)
    }
  }

  func remove(owner: Int, id: String) {
    entries[String(owner)]?.session.remove(id)
  }

  func send(owner: Int, ids: [String]) {
    entries[String(owner)]?.session.send(ids)
  }

  func stop(owner: Int) {
    entries[String(owner)]?.session.stop()
  }

  /// A fresh owner for files that arrived outside the send screen (a Mirror
  /// drop): the drop happens before the screen exists, so JavaScript cannot
  /// mint it. Counted from 1 while JavaScript starts near the clock's seconds,
  /// so a running app never hands out the same number twice.
  private static var nextOwner = 0
  func mintOwner() -> Int {
    Self.nextOwner += 1
    return Self.nextOwner
  }

  /// Files from outside the picker, kept under their owner until the send
  /// screen opens them; close discards them.
  func stage(owner: Int, picks: HomeFilePickStore) {
    let token = String(owner)
    parked.removeValue(forKey: token)?.close()
    parked[token] = picks
  }

  func close(owner: Int) {
    let token = String(owner)
    picker.cancel(owner: token)
    if let entry = entries.removeValue(forKey: token) {
      entry.session.close()
      entry.picks.close()
    }
    parked.removeValue(forKey: token)?.close()
    HomeFilesAdmission.shared.retire(owner: token)
  }

  func background() {
    for entry in entries.values { entry.session.background() }
  }

  /// A return to the foreground: the module admission that ended on the way
  /// out is replaced for every run, and each link reconnects so the screen
  /// shows the real state and Send Remaining can dial again.
  func appReturnedToForeground(admission: MirrorModuleLifecycle.Admission) {
    currentAdmission = admission
    for (token, entry) in entries {
      guard case .reserved = HomeFilesAdmission.shared.reserve(
        owner: token, macId: entry.macId, revision: entry.revision, admission: admission)
      else { continue }
      entry.session.reopen(macId: entry.macId, revision: entry.revision)
    }
  }

  /// Takes the module's current admission again for this exact run. False
  /// when there is nothing current to take.
  private func renew(owner: String, generation: UInt64) -> Bool {
    guard let entry = entries[owner], entry.admission.generation == generation,
      let admission = currentAdmission, admission.failure == nil
    else { return false }
    guard case .reserved = HomeFilesAdmission.shared.reserve(
      owner: owner, macId: entry.macId, revision: entry.revision, admission: admission)
    else { return false }
    return true
  }

  /// No admission: answer the screen instead of leaving it on "Connecting…",
  /// with the picks it already has so no row disappears.
  func unavailable(owner: Int) {
    let token = String(owner)
    if let entry = entries[token] {
      emit?(owner, Self.snapshot(.closed, picks: entry.picks))
    } else if let store = parked[token] {
      emit?(owner, Self.snapshot(.closed, picks: store))
    } else {
      emit?(owner, HomeFilesSnapshot(link: .closed))
    }
  }

  /// A module ended: close only runs whose admission already ended. A
  /// replacement module admitted meanwhile keeps its session, picks and link.
  func moduleEnded() {
    let ended = HomeFilesAdmission.shared.retireEnded()
    for token in ended {
      picker.cancel(owner: token)
      guard let entry = entries.removeValue(forKey: token) else { continue }
      entry.session.close()
      entry.picks.close()
    }
  }

  static func helloValues() throws -> (version: String, build: String, device: String) {
    let info = Bundle.main.infoDictionary ?? [:]
    let version = (info["CFBundleShortVersionString"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let build = (info["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let device = UIDevice.current.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let version, !version.isEmpty, let build, !build.isEmpty, !device.isEmpty else {
      throw MirrorModuleError.notConnected
    }
    return (version, build, device)
  }

  /// The event payload of the frozen contract: a full snapshot every time.
  nonisolated static func payload(_ snapshot: HomeFilesSnapshot, owner: Int) -> [String: Any] {
    var payload: [String: Any] = [
      "owner": owner,
      "link": snapshot.link.rawValue,
      "sending": snapshot.sending,
      "items": snapshot.items.map { item -> [String: Any] in
        var row: [String: Any] = [
          "id": item.id, "name": item.name, "bytes": Double(item.bytes),
          "state": item.state.rawValue, "sentBytes": Double(item.sentBytes),
        ]
        if let saved = item.savedName { row["savedName"] = saved }
        if let reason = item.reason { row["reason"] = reason.rawValue }
        return row
      },
    ]
    if let stop = snapshot.stop { payload["stop"] = stop.rawValue }
    if let folder = snapshot.folder { payload["folder"] = folder }
    return payload
  }
}
