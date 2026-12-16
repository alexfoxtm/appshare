import AppShareNetwork
import CoreFoundation
import Foundation

@MainActor
final class MirrorHomeBinding {
  private final class MountedView {
    weak var view: AppShareMirrorView?

    init(_ view: AppShareMirrorView) { self.view = view }
  }

  private let handoff: MirrorLiveHandoff.Made
  private weak var session: MirrorSession?
  private var mounted: [MountedView] = []

  private init(handoff: MirrorLiveHandoff.Made, session: MirrorSession) {
    self.handoff = handoff
    self.session = session
  }

  static func install(
    session: MirrorSession, info: [String: Any], device: String,
    dial: @escaping MirrorLocalDialer
  ) -> MirrorHomeBinding? {
    guard let flag = info["AppShareMirrorLiveEnabled"] as? NSNumber,
      CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
      let version = info["CFBundleShortVersionString"] as? String,
      !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let build = info["CFBundleVersion"] as? String,
      !build.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let handoff = MirrorLiveHandoff.make(session: session)
    else { return nil }
    session.transport = MirrorLiveTransport(
      dial: dial,
      // A v2 Mirror client: the same exact marked Hello, with singleWindow 2
      // in place of 1. The dedicated Terminal link nils it and is unchanged.
      hello: MirrorNegotiatedHello(
        appVersion: version, build: build, protocolVersion: 1, device: device,
        singleWindow: session.singleWindowVersion, mirrorControlConsent: 1),
      pictureSink: handoff.sink, isCurrentOwner: { [weak session] in session?.isCurrent(owner: $0) == true })
    return MirrorHomeBinding(handoff: handoff, session: session)
  }

  static func select(macId: String, revision: String) async throws -> MirrorHomeSelection {
    do {
      let ticket = try await HomeMirrorRoute.shared.select(macId: macId, revision: revision)
      return MirrorHomeSelection(
        revision: revision, current: { ticket.isCurrent },
        observe: { ticket.observe($0) }, removed: { ticket.removed() },
        savedWiFi: { ticket.isSavedWiFi || ticket.isSavedNetwork },
        // A transport loss retries only while the exact saved row is current
        // and the embedded engine can take it. A stale true costs at most one
        // bounded attempt.
        canReconnect: { ticket.canRetry(macId: macId, revision: revision) })
    } catch let error as HomeMirrorRouteError { throw failure(error) }
  }

  static func dial(macId: String, selection: MirrorHomeSelection?, deadline: ContinuousClock.Instant, isCurrent: @escaping @Sendable () -> Bool)
    async throws -> MirrorAuthenticatedConnection
  {
    do {
      guard let selection, selection.current() else { throw MirrorModuleError.homeRouteUnavailable }
      let opened = try await HomeMirrorRoute.shared.open(macId: macId, revision: selection.revision, deadline: deadline, isCurrent: isCurrent)
      guard let connection = opened.connectionIfCurrent() else {
        opened.close()
        throw MirrorModuleError.homeRouteUnavailable
      }
      return MirrorAuthenticatedConnection(
        connection: connection, isCurrent: { selection.current() && opened.connectionIfCurrent() != nil },
        removed: { if isCurrent() && selection.current() { selection.removed() } }, close: { opened.close() })
    } catch let error as HomeMirrorRouteError {
      throw failure(error)
    }
  }

  static func failure(_ error: HomeMirrorRouteError) -> MirrorModuleError {
    switch error {
    case .unavailable: return .homeRouteUnavailable
    case .ambiguous: return .homeRouteAmbiguous
    case .identityUnavailable: return .homeIdentityUnavailable
    case .pinMismatch: return .homePinMismatch
    case .protocolMismatch: return .homeProtocolMismatch
    case .connectionFailed: return .connectionFailed
    case .timeout: return .timeout
    }
  }

  func windowChanged(for view: AppShareMirrorView) {
    mounted.removeAll { $0.view == nil || $0.view === view }
    if view.window != nil {
      mounted.append(MountedView(view))
    }
    if let host = session?.liveViewHost, host.window != nil {
      if host === view { view.attach() }
      return
    }
    handoff.ingress.host(in: mounted.first?.view)
  }
}
