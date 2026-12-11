import ExpoModulesCore

/// `AppShareMirror`: functions and events for Macs, the connection and what
/// is shared (§4.1–§4.3). Every call returns a Promise; a rejection carries
/// a `MirrorError` (`code` + a line safe to show). Every event has a matching
/// `get…()`, so a screen that mounts late never waits for an event.
///
/// Session calls run on the main actor (see `MirrorSession`): the session
/// calls the view from there, and the view reads the session state there too.
public final class AppShareMirrorModule: Module {
  private let ownerID = UUID()
  @MainActor private var session: MirrorSession { MirrorSessionStore.shared.session }

  @MainActor private var ownsSession: Bool {
    let store = MirrorSessionStore.shared
    return store.home == nil || store.moduleOwner == ownerID
  }

  public func definition() -> ModuleDefinition {
    Name("AppShareMirror")

    Events(
      "onMacsChanged",
      "onConnectionStateChanged",
      "onSourcesChanged",
      "onShareStateChanged"
    )

    // MARK: - Choose a Mac (§4.1)

    AsyncFunction("startDiscovery") {
      // Nearby browsing and the Network peer list land with the transport
      // in a later round. Safe to call twice.
    }

    AsyncFunction("stopDiscovery") { }

    AsyncFunction("getMacs") { () -> [[String: Any]] in
      [] // Saved Macs first, then found Macs, each Mac once (round 3).
    }

    // The session observer below is the sole publisher of transitions: these
    // calls only resolve or reject. The matching getters serve late screens.

    // MARK: - Connect (§4.2)

    AsyncFunction("connect") { (macId: String, promise: Promise) in
      // The saved name for this Mac resolves here (round 3); today the id
      // stands in so the state machine is testable without the store.
      Task { @MainActor in
        do {
          guard self.ownsSession else { throw MirrorModuleError.cancelled }
          let result = try await self.session.connect(macId: macId, macName: macId)
          promise.resolve(result)
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("disconnect") { (promise: Promise) in
      Task { @MainActor in
        if self.ownsSession { await self.session.disconnect() }
        promise.resolve()
      }
    }

    AsyncFunction("getConnectionState") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(self.connectionPayload(self.session.connection))
      }
    }

    // MARK: - Share a screen, share an app window (§4.3)

    AsyncFunction("getSources") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(self.sourcesPayload(self.session.sources))
      }
    }

    AsyncFunction("shareScreen") { (options: [String: Any]?, promise: Promise) in
      Task { @MainActor in
        do {
          guard self.ownsSession else { throw MirrorModuleError.cancelled }
          let displayId = options?["displayId"] as? String
          let control = options?["control"] as? Bool
          try await self.session.shareScreen(displayId: displayId, control: control)
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("requestWindowChoices") { (options: [String: Any]?, promise: Promise) in
      promise.resolve([
        "offerId": "", "phase": "denied", "catalog": options?["catalog"] as? String ?? "running",
        "choices": [[String: Any]](), "page": 0, "pageCount": 0,
      ] as [String: Any])
    }

    AsyncFunction("shareWindowChoice") { (options: [String: Any], promise: Promise) in
      Task { @MainActor in
        do {
          guard
            let offerId = options["offerId"] as? String,
            let choiceId = options["choiceId"] as? String
          else {
            promise.reject("offerExpired", MirrorModuleError.offerExpired.message)
            return
          }
          try await self.session.shareWindow(offerId: offerId, choiceId: choiceId)
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("shareWindowId") { (options: [String: Any], promise: Promise) in
      Task { @MainActor in
        do {
          guard let windowId = options["windowId"] as? Int else {
            promise.reject("notOffered", MirrorModuleError.notConnected.message)
            return
          }
          try await self.session.shareWindowId(windowId)
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("stopSharing") { (promise: Promise) in
      Task { @MainActor in
        if self.ownsSession { await self.session.stopSharing() }
        promise.resolve()
      }
    }

    AsyncFunction("getShareState") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(self.sharePayload(self.session.share))
      }
    }

    // MARK: - View (§4.4)

    View(AppShareMirrorView.self) {
      ViewName("Mirror")
      Events("onViewportChange", "onPictureReady")
      Prop("startAt") { (view: AppShareMirrorView, value: String?) in
        view.startAt = value ?? "fit"
      }
      Prop("pinchEnabled") { (view: AppShareMirrorView, value: Bool?) in
        view.pinchEnabled = value ?? true
      }
      AsyncFunction("getViewport") { (view: AppShareMirrorView) -> [String: Any] in
        view.currentViewport()
      }
      AsyncFunction("fit") { (view: AppShareMirrorView, options: [String: Any]?) -> [String: Any] in
        view.fit(animated: options?["animated"] as? Bool ?? true)
      }
      AsyncFunction("setZoom") {
        (view: AppShareMirrorView, zoom: Double, options: [String: Any]?) throws -> [String: Any] in
        let anchor: MirrorGeometry.Point? = {
          guard
            let raw = options?["anchor"] as? [String: Any],
            let x = raw["x"] as? Double, let y = raw["y"] as? Double
          else { return nil }
          return MirrorGeometry.Point(x: x, y: y)
        }()
        do {
          return try view.setZoom(zoom, anchor: anchor, animated: options?["animated"] as? Bool ?? true)
        } catch let error as MirrorModuleError {
          throw self.mirrorError(error)
        }
      }
      AsyncFunction("zoomBy") {
        (view: AppShareMirrorView, factor: Double, options: [String: Any]?) throws -> [String: Any] in
        let anchor: MirrorGeometry.Point? = {
          guard
            let raw = options?["anchor"] as? [String: Any],
            let x = raw["x"] as? Double, let y = raw["y"] as? Double
          else { return nil }
          return MirrorGeometry.Point(x: x, y: y)
        }()
        do {
          return try view.zoomBy(factor, anchor: anchor, animated: options?["animated"] as? Bool ?? true)
        } catch let error as MirrorModuleError {
          throw self.mirrorError(error)
        }
      }
      OnViewDidUpdateProps { (view: AppShareMirrorView) in
        view.attach()
      }
    }

    OnCreate { [weak self] in
      // The observer properties are main-actor isolated: install them there.
      Task { @MainActor [weak self] in
        guard let self else { return }
        let store = MirrorSessionStore.shared
        let replacing = store.home != nil && store.moduleOwner != nil && store.moduleOwner != self.ownerID
        store.moduleOwner = self.ownerID
        if replacing { await store.session.disconnect() }
        guard store.moduleOwner == self.ownerID else { return }
        store.session.onConnection = { [weak self] state in self?.sendConnection(state) }
        store.session.onShare = { [weak self] state in self?.sendShare(state) }
        store.session.onSources = { [weak self] state in self?.sendSources(state) }
      }
    }

    OnDestroy {
      let owner = self.ownerID
      Task { @MainActor in
        let store = MirrorSessionStore.shared
        guard store.moduleOwner == owner else { return }
        store.moduleOwner = nil
        if store.home != nil { await store.session.disconnect() }
      }
    }

    OnAppEntersBackground {
      let owner = self.ownerID
      Task { @MainActor in
        let store = MirrorSessionStore.shared
        guard store.home != nil, store.moduleOwner == owner else { return }
        await store.session.disconnect()
      }
    }
  }

  /// The public error code reaches JavaScript: the `code:` argument is
  /// what Expo 58 infers the rejection code from.
  private func mirrorError(_ error: MirrorModuleError) -> Exception {
    Exception(name: error.code, description: error.message, code: error.code)
  }

  // MARK: - Payloads (the §3 shapes, invariant across devices)

  /// Pure over the passed state: the observers hand the new value over, so
  /// these never read the main-actor session off the main thread.
  private func connectionPayload(_ connection: MirrorSession.Connection) -> [String: Any] {
    switch connection {
    case .idle: return ["phase": "idle"]
    case let .connecting(macId): return ["phase": "connecting", "macId": macId]
    case let .connected(macId, macName, route):
      return ["phase": "connected", "macId": macId, "macName": macName, "route": route]
    case let .reconnecting(macId, attempt):
      return ["phase": "reconnecting", "macId": macId, "attempt": attempt]
    case let .closed(macId, reason, message, willRetry):
      var payload: [String: Any] = [
        "phase": "closed", "macId": macId, "reason": reason, "willRetry": willRetry,
      ]
      if let message { payload["message"] = message }
      return payload
    }
  }

  private func sharePayload(_ share: MirrorSession.Share) -> [String: Any] {
    switch share {
    case .none: return ["phase": "none"]
    case let .starting(target): return ["phase": "starting", "target": target]
    case let .sharingScreen(picture):
      return [
        "phase": "sharing", "target": "screen",
        "picture": ["width": picture.width, "height": picture.height],
      ]
    case let .sharingWindow(app, title, picture):
      return [
        "phase": "sharing", "target": "window", "app": app, "title": title,
        "picture": ["width": picture.width, "height": picture.height],
      ]
    case .switching: return ["phase": "switching"]
    case let .ended(reason): return ["phase": "ended", "reason": reason]
    }
  }

  private func sourcesPayload(_ sources: MirrorSession.Sources) -> [String: Any] {
    var screen: [String: Any] = [
      "offered": sources.screenOffered,
      "displays": sources.displays.map { ["id": $0.id, "name": $0.name] as [String: Any] },
      "canControl": sources.canControl,
    ]
    if let displayId = sources.displayId { screen["currentDisplayId"] = displayId }
    return [
      "screen": screen,
      "window": ["offered": sources.windowOffered] as [String: Any],
      "siblings": [[String: Any]](),
    ]
  }

  private func sendConnection(_ state: MirrorSession.Connection) {
    sendEvent("onConnectionStateChanged", connectionPayload(state))
  }

  private func sendShare(_ state: MirrorSession.Share) {
    sendEvent("onShareStateChanged", sharePayload(state))
  }

  private func sendSources(_ state: MirrorSession.Sources) {
    sendEvent("onSourcesChanged", sourcesPayload(state))
  }
}
