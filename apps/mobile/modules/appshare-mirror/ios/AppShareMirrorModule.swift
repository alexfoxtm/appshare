import ExpoModulesCore
import Network
import os
import UIKit

/// `AppShareMirror`: functions and events for Macs, the connection and what
/// is shared (§4.1–§4.3). Async calls return a Promise; a rejection carries
/// a `MirrorError` (`code` + a line safe to show). Every event has a matching
/// `get…()`, so a screen that mounts late never waits for an event.
///
/// Session calls run on the main actor (see `MirrorSession`): the session
/// calls the view from there, and the view reads the session state there too.
public final class AppShareMirrorModule: Module {
  private static let lifecycle = MirrorModuleLifecycle()
  // Pin the installed session and ticket across a nonblocking read. Admission.failure
  // can wait behind a socket handoff, so invalidate this binding with each lifecycle end.
  private struct HomeReader: Sendable {
    let owner: UUID
    let session: MirrorSession
    let admission: MirrorModuleLifecycle.Admission
  }

  private static let homeReader = OSAllocatedUnfairLock<HomeReader?>(initialState: nil)
  private let ownerID = UUID()
  private let routeFocus = OSAllocatedUnfairLock<MirrorRouteFocus?>(initialState: nil)
  /// The one pending background settlement and when it began, so a quick
  /// return can cancel it and a lasting one still runs.
  private struct BackgroundHold: Sendable {
    let began: ContinuousClock.Instant
    let task: Task<Void, Never>
  }
  private let backgroundHold = OSAllocatedUnfairLock<BackgroundHold?>(initialState: nil)
  private let keyRepeat = OSAllocatedUnfairLock<String?>(initialState: nil)
  // One default-path monitor per module instance: a coalesced path change is
  // one fast retry, and the session's floor holds a storm.
  private let pathSummary = OSAllocatedUnfairLock<String?>(initialState: nil)
  private var pathMonitor: NWPathMonitor?
  @MainActor private var session: MirrorSession { MirrorSessionStore.shared.session }

  /// The live view's own window is the screen being shared; before it mounts,
  /// the key window is the screen the person acted on. Never the first of
  /// Stage Manager's unordered foreground-active scenes (#209).
  @MainActor private var displayFPS: Int {
    MirrorScreenRate.maximum(of: session.liveViewHost?.window)
  }

  @MainActor private var ownsSession: Bool {
    let store = MirrorSessionStore.shared
    return store.home == nil || (store.moduleOwner == ownerID && Self.lifecycle.isOwner(ownerID))
  }

  /// Watch the default network so a waiting retry dials at once on a path
  /// change. The first snapshot is not a change; the session's floor holds a storm.
  private func startPathWatch() {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let summary = "\(path.status)|"
        + path.availableInterfaces.map { String(describing: $0.type) }.sorted().joined(separator: ",")
      let changed = self.pathSummary.withLock { last -> Bool in
        defer { last = summary }
        return last != nil && last != summary
      }
      // Dialing with no network would spend one of the few attempts.
      guard path.status == .satisfied else { return }
      // An expensive or constrained path is metered: the session refuses the
      // overlay retry on it. The first snapshot still reports its cost.
      let metered = path.isExpensive || path.isConstrained
      Task { @MainActor in
        let session = MirrorSessionStore.shared.session
        session.networkPathCostChanged(metered: metered)
        guard changed else { return }
        session.networkPathChanged()
      }
    }
    monitor.start(queue: DispatchQueue(label: "appshare.mirror.path"))
    pathMonitor = monitor
  }

  private func stopPathWatch() {
    pathMonitor?.cancel()
    pathMonitor = nil
    pathSummary.withLock { $0 = nil }
  }

  public func definition() -> ModuleDefinition {
    Name("AppShareMirror")

    Events(
      "onConnectionStateChanged",
      "onSourcesChanged",
      "onShareStateChanged",
      "onSlowLinkChanged",
      "onHostSettingsChanged",
      "onWindowArtwork",
      "onTextInputFocus",
      "homeFiles"
    )

    // MARK: - Choose a Mac (§4.1)

    AsyncFunction("isHomeMirrorAvailable") { (promise: Promise) in
      Task { @MainActor in promise.resolve(MirrorSessionStore.shared.home != nil) }
    }

    // The session observer below is the sole publisher of transitions: these
    // calls only resolve or reject. The matching getters serve late screens.

    // MARK: - Connect (§4.2)

    AsyncFunction("connect") { (macId: String, promise: Promise) in
      Task { @MainActor in
        do {
          let store = MirrorSessionStore.shared
          guard store.home == nil else { throw MirrorModuleError.homeRouteUnavailable }
          let result = try await store.session.connect(macId: macId, macName: macId)
          promise.resolve(result)
        } catch {
          let failure = MirrorModuleError.connectFailure(error)
          promise.reject(failure.code, failure.message)
        }
      }
    }

    AsyncFunction("disconnect") { (promise: Promise) in
      Task { @MainActor in
        if self.ownsSession { await self.session.disconnect() }
        promise.resolve()
      }
    }

    AsyncFunction("prepareRoute") { (_: String, promise: Promise) in
      let failure = MirrorModuleError.homeRouteUnavailable
      promise.reject(failure.code, failure.message)
    }

    AsyncFunction("prepareHomeRoute") { (macId: String, revision: String, promise: Promise) in
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          let admission = try self.routeAdmission(requested)
          let selection = try await MirrorHomeBinding.select(macId: macId, revision: revision)
          _ = try self.routeAdmission(requested)
          promise.resolve(try self.session.prepareRoute(macId: macId, selection: selection, admission: admission))
        } catch {
          let failure = MirrorModuleError.connectFailure(error)
          promise.reject(failure.code, failure.message)
        }
      }
    }

    AsyncFunction("connectRoute") { (macId: String, attempt: String, macName: String?, promise: Promise) in
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          let admission = try self.routeAdmission(requested)
          let session = self.session
          Self.homeReader.withLock { reader in
            if admission.failure == nil {
              reader = HomeReader(owner: self.ownerID, session: session, admission: admission)
            }
          }
          let result = try await session.connectRoute(
            macId: macId, attempt: attempt, macName: macName, admission: admission)
          promise.resolve(result)
        } catch {
          let failure = MirrorModuleError.connectFailure(error)
          promise.reject(failure.code, failure.message)
        }
      }
    }

    Function("currentHomeRouteFailure") { (macId: String, attempt: String) -> String? in
      let owner = self.ownerID
      return Self.homeReader.withLockIfAvailable { reader -> String? in
        guard let reader, reader.owner == owner else { return nil }
        return reader.session.currentHomeRouteFailure(
          macId: macId, attempt: attempt, admission: reader.admission)
      } ?? nil
    }

    Function("currentMirrorStartOutcome") { (macId: String, attempt: String) -> String? in
      let owner = self.ownerID
      return Self.homeReader.withLockIfAvailable { reader -> String? in
        guard let reader, reader.owner == owner else { return nil }
        return reader.session.currentMirrorStartOutcome(
          macId: macId, attempt: attempt, admission: reader.admission)
      } ?? nil
    }

    AsyncFunction("releaseRoute") { (attempt: String, promise: Promise) in
      Task { @MainActor in
        if self.ownsSession { await self.session.releaseRoute(attempt) }
        promise.resolve()
      }
    }

    AsyncFunction("disconnectRoute") { (token: String, promise: Promise) in
      Task { @MainActor in
        if self.ownsSession { await self.session.disconnectRoute(token) }
        promise.resolve()
      }
    }

    AsyncFunction("stopSharingRoute") { (token: String, promise: Promise) in
      Task { @MainActor in
        if self.ownsSession { await self.session.stopSharingRoute(token) }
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

    // The icons kept for the live choices list, so a screen that mounts late
    // never waits for the event. Empty on a Mac that sends none.
    AsyncFunction("getWindowArtwork") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(self.session.windowArtwork.map(self.windowArtworkPayload))
      }
    }

    // One drawn row's still ask. The session re-checks the live offer and
    // resolves without sending on any doubt; an absent or stale list is
    // silence, never a rejection.
    AsyncFunction("requestWindowStill") { (options: [String: Any], promise: Promise) in
      Task { @MainActor in
        guard let offerId = options["offerId"] as? String,
          let choiceId = options["choiceId"] as? String
        else {
          promise.resolve()
          return
        }
        self.session.requestWindowStill(offerId: offerId, choiceId: choiceId)
        promise.resolve()
      }
    }

    // The installed catalog ask: kind 202 with exactly action and allApps.
    // The session re-checks the live offer and sends nothing on any doubt;
    // the rows are the Mac's answer for that offer, never the list's rows
    // from before the ask.
    AsyncFunction("requestInstalledApps") { (options: [String: Any], promise: Promise) in
      Task { @MainActor in
        guard let offerId = options["offerId"] as? String else {
          promise.resolve([])
          return
        }
        let apps = await self.session.requestInstalledApps(offerId: offerId)
        promise.resolve(apps.map(self.installedAppPayload))
      }
    }

    // One installed row's open ask. The session checks the live exact offer
    // and both opaque ids before sending anything, and the Mac's one reply is
    // the whole answer: any doubt is couldNotOpen.
    AsyncFunction("openInstalledApp") { (options: [String: Any], promise: Promise) in
      Task { @MainActor in
        guard let offerId = options["offerId"] as? String,
          let choiceId = options["choiceId"] as? String
        else {
          promise.resolve(["outcome": "couldNotOpen"])
          return
        }
        let answer = await self.session.openInstalledApp(offerId: offerId, choiceId: choiceId)
        var payload: [String: Any] = ["outcome": answer.outcome]
        if let note = answer.note { payload["note"] = note }
        promise.resolve(payload)
      }
    }

    // Navigation events run these synchronously. A delayed Expo share call can
    // only pick up the exact ticket it was given, even after focus returns.
    Function("beginRouteFocus") { (macId: String) -> String in
      let focus = MirrorRouteFocus(macId: macId)
      self.setRouteFocus(focus)
      return focus.id
    }

    Function("endRouteFocus") { (id: String) in
      self.setRouteFocus(nil, ending: id)
    }

    AsyncFunction("shareRoute") { (owner: String, focusId: String, selection: [String: Any], promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          switch selection["target"] as? String {
          case "screen":
            try await self.session.shareScreen(
              displayId: selection["displayId"] as? String,
              preferences: MirrorStreamPreferences(selection: selection),
              displayFPS: self.displayFPS, expectedOwner: owner, focus: focus,
              isAppActive: { UIApplication.shared.applicationState == .active })
          case "macWindow":
            guard selection.count == 1 else { throw MirrorModuleError.notOffered }
            try await self.session.shareMacWindow(
              expectedOwner: owner, focus: focus,
              isAppActive: { UIApplication.shared.applicationState == .active })
          case "windowId":
            guard let windowId = selection["windowId"] as? Int else {
              throw MirrorModuleError.notOffered
            }
            try await self.session.shareWindowId(windowId, expectedOwner: owner)
          case "windowChoice":
            guard selection.count == 3,
              let offerId = selection["offerId"] as? String,
              let choiceId = selection["choiceId"] as? String
            else { throw MirrorModuleError.offerExpired }
            try await self.session.shareWindow(
              offerId: offerId, choiceId: choiceId, expectedOwner: owner, focus: focus,
              isAppActive: { UIApplication.shared.applicationState == .active })
          default:
            throw MirrorModuleError.notOffered
          }
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("shareScreen") { (options: [String: Any]?, promise: Promise) in
      Task { @MainActor in
        do {
          guard self.ownsSession, MirrorSessionStore.shared.home == nil else { throw MirrorModuleError.cancelled }
          let displayId = options?["displayId"] as? String
          let control = options?["control"] as? Bool
          try await self.session.shareScreen(
            displayId: displayId, control: control,
            preferences: options.flatMap { MirrorStreamPreferences(selection: $0) },
            displayFPS: self.displayFPS)
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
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

    // The last slow-link verdict, so a screen that mounts late never waits
    // for an event. Absent on a native build before it: JS shows nothing.
    AsyncFunction("getSlowLink") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(self.session.isSlowLink)
      }
    }

    // MARK: - Stream quality (host settings, kinds 16/17)
    //
    // The Mac's own settings are the only quality state: these read them and
    // change one field. No call here shares, resizes or reopens anything.

    AsyncFunction("getHostSettings") { (promise: Promise) in
      Task { @MainActor in promise.resolve(self.hostSettingsPayload()) }
    }

    AsyncFunction("changeQuality") { (bitrate: Double?, promise: Promise) in
      Task { @MainActor in
        do {
          let exact: Int?
          if let bitrate {
            guard let value = Int(exactly: bitrate), value > 0 else {
              throw MirrorModuleError.notOffered
            }
            exact = value
          } else {
            exact = nil
          }
          let answer = try await self.session.changeQuality(exact)
          promise.resolve(self.qualityAnswerPayload(answer))
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    // One row's change: maxFPS, bitrate or captureScale; a null value returns
    // it to Auto. The session checks the value against the Mac's own choices.
    AsyncFunction("changeQualityField") { (field: String, value: Double?, promise: Promise) in
      Task { @MainActor in
        do {
          guard let field = MirrorQualityField(rawValue: field) else {
            throw MirrorModuleError.notOffered
          }
          let answer = try await self.session.changeQualityField(field, value: value)
          promise.resolve(self.qualityAnswerPayload(answer))
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    // MARK: - Mac-approved control (331 control; merge block)

    AsyncFunction("takeRouteControl") { (owner: String, focusId: String, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          try self.session.takeControl(
            owner: owner, focus: focus,
            isAppActive: { UIApplication.shared.applicationState == .active })
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("notOffered", MirrorModuleError.notOffered.message)
        }
      }
    }

    AsyncFunction("requestRouteControl") {
      (owner: String, focusId: String, revision: String, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          try await self.session.requestControl(
            owner: owner, focus: focus, revision: revision,
            isAppActive: { UIApplication.shared.applicationState == .active })
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("stopRouteControl") {
      (owner: String, focusId: String, revision: String, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          try await self.session.stopControl(
            owner: owner, focus: focus, revision: revision,
            isAppActive: { UIApplication.shared.applicationState == .active })
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("setMirrorAudio") {
      (owner: String, focusId: String, revision: String, feature: String, enabled: Bool, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          try await self.session.setMirrorAudio(
            owner: owner, focus: focus, revision: revision, feature: feature, enabled: enabled,
            isAppActive: { UIApplication.shared.applicationState == .active })
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("notOffered", MirrorModuleError.notOffered.message)
        }
      }
    }

    AsyncFunction("setOnlyDisplay") {
      (owner: String, focusId: String, revision: String, enabled: Bool, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          try await self.session.setOnlyDisplay(
            owner: owner, focus: focus, revision: revision, enabled: enabled,
            isAppActive: { UIApplication.shared.applicationState == .active })
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("setRouteKeyboard") {
      (owner: String, focusId: String, visible: Bool, revision: String, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          try self.session.setKeyboard(
            owner: owner, focus: focus, visible: visible, revision: revision,
            isAppActive: { UIApplication.shared.applicationState == .active })
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("dismissKeyboard") { (owner: String?, promise: Promise) in
      Task { @MainActor in
        do {
          try self.session.dismissLocalKeyboard(owner: owner)
          promise.resolve()
        } catch {
          promise.reject("superseded", MirrorModuleError.superseded.message)
        }
      }
    }

    Function("beginKeyRepeat") { () -> String in
      let id = UUID().uuidString
      self.keyRepeat.withLock { $0 = id }
      return id
    }
    Function("endKeyRepeat") { (id: String) in
      self.keyRepeat.withLock { if $0 == id { $0 = nil } }
    }
    AsyncFunction("sendRouteKey") {
      (owner: String, focusId: String, hidUsage: Double, modifiers: Double, revision: String,
        repeatID: String, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          // The wire carries a USB HID usage and the event's modifier field;
          // only whole numbers reach the stroke (checked again natively).
          guard hidUsage > 0, hidUsage <= 255, hidUsage.rounded() == hidUsage,
            modifiers >= 0, modifiers <= Double(UInt32.max), modifiers.rounded() == modifiers
          else {
            throw MirrorModuleError.notOffered
          }
          let repeating: (() -> Bool)? = repeatID.isEmpty ? nil : {
            self.keyRepeat.withLock { $0 == repeatID }
          }
          try await self.session.sendKey(
            owner: owner, focus: focus, hidUsage: UInt32(hidUsage),
            modifiers: UInt32(modifiers), revision: revision, repeating: repeating)
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("sendRouteText") {
      (owner: String, focusId: String, text: String, revision: String, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          try await self.session.sendText(
            owner: owner, focus: focus, text: text, revision: revision)
          promise.resolve()
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("setRouteInputMode") {
      (owner: String, focusId: String, mode: String, revision: String, promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          let snapshot = try self.session.setInputMode(
            owner: owner, focus: focus, mode: mode, revision: revision)
          promise.resolve(snapshot)
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    AsyncFunction("selectSpace") {
      (owner: String, focusId: String, ownership: String, revision: String, space: String,
        promise: Promise) in
      let focus = self.routeFocus.withLock { $0?.id == focusId ? $0 : nil }
      let requested = Self.lifecycle.admission(for: self.ownerID)
      Task { @MainActor in
        do {
          _ = try self.routeAdmission(requested)
          guard let focus, focus.isActive else { throw MirrorModuleError.cancelled }
          let outcome = try self.session.selectSpace(
            owner: owner, focus: focus, ownership: ownership, revision: revision, space: space)
          promise.resolve(["outcome": outcome])
        } catch let error as MirrorModuleError {
          promise.reject(error.code, error.message)
        } catch {
          promise.reject("timeout", MirrorModuleError.timeout.message)
        }
      }
    }

    // MARK: - View (§4.4)

    View(AppShareMirrorView.self) {
      ViewName("Mirror")
      Events(
        "onViewportChange", "onPictureReady", "onTakeControl", "onNotice",
        "onTextSelectionChange", "onDropFiles")
      Prop("startAt") { (view: AppShareMirrorView, value: String?) in
        view.startAt = value ?? "fit"
      }
      Prop("pinchEnabled") { (view: AppShareMirrorView, value: Bool?) in
        view.pinchEnabled = value ?? true
      }
      Prop("maxFrameRate") { (view: AppShareMirrorView, value: Int?) in
        view.maxFrameRate = value
      }
      Prop("maxStreamLongEdge") { (view: AppShareMirrorView, value: Int?) in
        view.maxStreamLongEdge = value
      }
      Prop("matchRequestSize") { (view: AppShareMirrorView, value: [String: Any]?) in
        view.matchRequestSize = value.flatMap { raw in
          guard let width = (raw["width"] as? NSNumber)?.doubleValue,
            let height = (raw["height"] as? NSNumber)?.doubleValue
          else { return nil }
          return MirrorGeometry.Size(width: width, height: height)
        }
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
      AsyncFunction("fill") { (view: AppShareMirrorView, options: [String: Any]?) throws -> [String: Any] in
        do {
          return try view.fill(animated: options?["animated"] as? Bool ?? true)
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

    // MARK: - Select text

    // The still is native-only: JavaScript asks whether this device can show
    // it, then shows it on the live view. The frame itself never crosses.
    Function("isTextSelectionSupported") { () -> Bool in MirrorTextSelectionView.isSupported }

    AsyncFunction("beginTextSelection") { (promise: Promise) in
      Task { @MainActor in
        let host = MirrorSessionStore.shared.session.liveViewHost
        promise.resolve(host?.beginTextSelection() ?? false)
      }
    }

    // MARK: - Terminal (§4.5)

    // The exact one-use owner of an approved local Terminal. Registered by
    // AppShareMirror beside its other functions; no new transport or capability.
    Function("reserveHomeTerminal") { (owner: String, macId: String, revision: String) -> Bool in
      guard Self.lifecycle.isOwner(self.ownerID),
        case .success(let admission) = Self.lifecycle.admission(for: self.ownerID),
        admission.failure == nil
      else { return false }
      return HomeTerminalAdmission.shared.reserve(
        owner: owner, macId: macId, revision: revision, admission: admission)
    }

    Function("cancelHomeTerminal") { (owner: String) in
      // Irreversible on the caller's thread: the exact slot is gone before this
      // returns, so a later reserve cannot be blocked by an abandoned one. The
      // captured view is ended and wiped on the native context.
      HomeTerminalAdmission.shared.retire(owner: owner)
      Task { @MainActor in HomeTerminalView.cancel(owner: owner) }
    }

    AsyncFunction("sendHomeTerminalKey") {
      (owner: String, sequence: Double, key: String, promise: Promise) in
      Task { @MainActor in
        promise.resolve(HomeTerminalView.sendKey(owner: owner, sequence: sequence, key: key))
      }
    }

    // The generation-aware form the JS toolbar uses when it is present: a key
    // from an ended or replaced input episode is refused, never delivered
    // across a resume.
    AsyncFunction("sendHomeTerminalKeyForPresentation") {
      (owner: String, sequence: Double, key: String, generation: Double, promise: Promise) in
      Task { @MainActor in
        promise.resolve(
          HomeTerminalView.sendKey(
            owner: owner, sequence: sequence, key: key, generation: generation))
      }
    }

    // An owned confirmation (leave/end Alert) is an app window over the
    // Terminal, not a leave: while it holds, the 120s foreground bound never
    // runs under a pending answer. Each opening owns its token.
    Function("holdHomeTerminalConfirmation") { (owner: String, token: Double, held: Bool) in
      Task { @MainActor in
        HomeTerminalView.holdConfirmation(owner: owner, token: token, held: held)
      }
    }

    // Read-only reconciliation when RN focus and native view events arrive in
    // a different order. Never opens or resumes an attachment.
    AsyncFunction("currentHomeTerminalInputPresentation") {
      (owner: String, promise: Promise) in
      Task { @MainActor in
        promise.resolve(HomeTerminalView.inputPresentation(owner: owner))
      }
    }

    // A second named view on this module: the Terminal is its own connection
    // and never shares the Mirror picture, window or input paths.
    View(HomeTerminalView.self) {
      ViewName("HomeTerminal")
      Events("onStatus")
      Prop("selection") { (view: HomeTerminalView, value: [String: Any]?) in
        view.selection = value
      }
      Prop("terminalStyle") { (view: HomeTerminalView, value: [String: Any]?) in
        view.terminalStyle = value
      }
      Prop("contentInsetLeft") { (view: HomeTerminalView, value: Double) in
        view.contentInsetLeft = value
      }
      Prop("contentInsetTop") { (view: HomeTerminalView, value: Double) in
        view.contentInsetTop = value
      }
      Prop("viewerActive") { (view: HomeTerminalView, value: Bool) in
        view.viewerActive = value
      }
      OnViewDidUpdateProps { (view: HomeTerminalView) in
        view.mountIfPossible()
      }
    }

    // MARK: - Files

    // The dedicated files link. The reservation is taken synchronously here,
    // before any dial, so Mirror or Terminal cannot start in between; the
    // session itself starts on the main actor.
    Function("openHomeFiles") { (owner: Double, macId: String, revision: String) in
      guard let number = Self.ownerNumber(owner) else { return }
      guard Self.lifecycle.isOwner(self.ownerID),
        case .success(let admission) = Self.lifecycle.admission(for: self.ownerID),
        admission.failure == nil
      else {
        // No admission: the screen must hear an answer, not stay on
        // "Connecting…" for ever.
        Task { @MainActor in HomeFileCenter.shared.unavailable(owner: number) }
        return
      }
      let reservation = HomeFilesAdmission.shared.reserve(
        owner: String(number), macId: macId, revision: revision, admission: admission)
      Task { @MainActor in
        HomeFileCenter.shared.open(
          owner: number, macId: macId, revision: revision, reservation: reservation,
          lifecycle: admission)
      }
    }

    Function("closeHomeFiles") { (owner: Double) in
      guard let number = Self.ownerNumber(owner) else { return }
      HomeFilesAdmission.shared.retire(owner: String(number))
      Task { @MainActor in HomeFileCenter.shared.close(owner: number) }
    }

    AsyncFunction("pickHomeFiles") { (owner: Double, kind: String, promise: Promise) in
      Task { @MainActor in
        guard let number = Self.ownerNumber(owner), kind == "photos" || kind == "files" else {
          let failure = MirrorModuleError.notOffered
          promise.reject(failure.code, failure.message)
          return
        }
        guard let presenter = HomeFilesPicker.presenter() else {
          let failure = MirrorModuleError.busy
          promise.reject(failure.code, failure.message)
          return
        }
        let presented = HomeFileCenter.shared.pick(
          owner: number, kind: kind == "photos" ? .photos : .files, from: presenter
        ) { outcome in
          promise.resolve(["added": outcome.added, "refused": outcome.refused])
        }
        if !presented {
          // Already open, or no room left: nothing was shown, so say so
          // instead of answering as if a pick had run and taken nothing.
          let failure = MirrorModuleError.busy
          promise.reject(failure.code, failure.message)
        }
      }
    }

    Function("removeHomeFile") { (owner: Double, id: String) in
      guard let number = Self.ownerNumber(owner) else { return }
      Task { @MainActor in HomeFileCenter.shared.remove(owner: number, id: id) }
    }

    Function("sendHomeFiles") { (owner: Double, ids: [String]) in
      guard let number = Self.ownerNumber(owner) else { return }
      Task { @MainActor in HomeFileCenter.shared.send(owner: number, ids: ids) }
    }

    Function("stopHomeFiles") { (owner: Double) in
      guard let number = Self.ownerNumber(owner) else { return }
      Task { @MainActor in HomeFileCenter.shared.stop(owner: number) }
    }

    OnCreate { [weak self] in
      guard let self else { return }
      Task { @MainActor [weak self] in
        HomeFileCenter.shared.emit = { [weak self] owner, snapshot in
          self?.sendEvent("homeFiles", HomeFileCenter.payload(snapshot, owner: owner))
        }
      }
      let owner = self.ownerID
      self.startPathWatch()
      Self.homeReader.withLock { reader in
        if reader?.owner != owner { reader = nil }
        Self.lifecycle.activate(owner)
      }
      let retired = Self.retireTerminal()
      Task { @MainActor [weak self] in
        guard let self else { return }
        HomeTerminalView.cancel(owners: retired)
        let store = MirrorSessionStore.shared
        // Synchronous admission (reserveHomeTerminal) reads this snapshot.
        HomeRouteGate.shared.setInstalled(store.home != nil)
        if store.home != nil {
          let state = UIApplication.shared.applicationState
          if state == .background {
            Self.lifecycle.enterBackground(owner)
            HomeTerminalView.cancel(owners: Self.retireTerminal())
          }
          if state == .active { Self.lifecycle.enterForeground(owner) }
          store.session.retireEndedAdmission()
        }
        guard Self.lifecycle.isOwner(owner) else { return }
        store.moduleOwner = owner
        store.session.registerControlFocus(self.routeFocus.withLock { $0 })
        store.session.onConnection = { [weak self] state in self?.sendConnection(state) }
        store.session.onShare = { [weak self] state in self?.sendShare(state) }
        store.session.onSources = { [weak self] state in self?.sendSources(state) }
        store.session.onSlowLink = { [weak self] slow in
          self?.sendEvent("onSlowLinkChanged", ["slow": slow])
        }
        store.session.onHostSettings = { [weak self] _ in self?.sendHostSettings() }
        store.session.onWindowArtwork = { [weak self] artwork in
          self?.sendWindowArtwork(artwork)
        }
        store.session.onTextInputFocus = { [weak self] focus in
          self?.sendTextInputFocus(focus)
        }
      }
    }

    OnDestroy {
      self.stopPathWatch()
      // The module is going away: a held background must not settle after it.
      self.endBackgroundHold(force: true)
      self.setRouteFocus(nil)
      let owner = self.ownerID
      Self.homeReader.withLock { reader in
        if reader?.owner == owner { reader = nil }
        Self.lifecycle.destroy(owner)
      }
      // Retire only a reservation whose admission already ended. A replacement
      // admitted meanwhile keeps its reservation and its view; delayed cleanup
      // only touches captured owners.
      let retired = Self.retireTerminal()
      Task { @MainActor in
        HomeTerminalView.cancel(owners: retired)
        HomeFileCenter.shared.moduleEnded()
        let store = MirrorSessionStore.shared
        if store.home != nil { store.session.retireEndedAdmission() }
        guard store.moduleOwner == owner else { return }
        store.moduleOwner = nil
      }
    }

    OnAppEntersBackground {
      // A posture change can hand the scene over and report a background for
      // a moment. Hold it for the same grace the JS route uses before ending
      // the admission and the route connection; a lasting background still
      // ends both. The route owns the focus lifetime either way.
      self.holdBackground(self.ownerID)
      let retired = Self.retireTerminal()
      Task { @MainActor in
        HomeTerminalView.cancel(owners: retired)
        HomeFileCenter.shared.background()
      }
    }

    OnAppEntersForeground {
      self.endBackgroundHold()
      Self.lifecycle.enterForeground(self.ownerID)
      Task { @MainActor in
        // A retry that survived a brief inactive period dials at once on return.
        MirrorSessionStore.shared.session.appReturnedToForeground()
      }
    }

    // The files reconnect runs here, never at "will enter foreground": its
    // first step refuses a background app, and iOS has not changed the state
    // yet at that earlier event.
    OnAppBecomesActive {
      self.endBackgroundHold()
      let owner = self.ownerID
      Task { @MainActor in
        // The same for the files screen: renew its admission and reconnect,
        // so its state is real again and Send Remaining can dial.
        if case .success(let admission) = Self.lifecycle.admission(for: owner) {
          HomeFileCenter.shared.appReturnedToForeground(admission: admission)
        }
      }
    }
  }

  /**
   * How long a reported background is held before it ends the admission and
   * the route connection. Matches MIRROR_BACKGROUND_GRACE_MS in
   * apps/mobile/src/features/mirror/mirrorPresence.ts: the JS route keeps the
   * stage for the same time, so a posture handoff is a re-layout on both
   * sides and a lasting background still leaves on both.
   */
  private static let backgroundGrace = Duration.milliseconds(1_500)

  /**
   * Holds a reported background for the posture grace. A quick return
   * cancels it in `endBackgroundHold`; otherwise the admission ends and an
   * ended admission retires the route connection exactly as before.
   */
  private func holdBackground(_ owner: UUID) {
    let began = ContinuousClock.now
    let grace = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.backgroundGrace)
      guard !Task.isCancelled, let self else { return }
      // Only the hold that is still current may settle: a newer background
      // owns the slot now.
      let owns = self.backgroundHold.withLock { current -> Bool in
        guard let held = current, held.began == began else { return false }
        current = nil
        return true
      }
      guard owns else { return }
      Self.homeReader.withLock { reader in
        if reader?.owner == owner { reader = nil }
        Self.lifecycle.enterBackground(owner)
      }
      let store = MirrorSessionStore.shared
      if store.home != nil { store.session.retireEndedAdmission() }
    }
    backgroundHold.withLock { current in
      if let held = current {
        // A hold past the grace is already settling: leave it, or its leave
        // would be lost when a later quick return cancels this newer one.
        guard ContinuousClock.now - held.began < Self.backgroundGrace else {
          grace.cancel()
          return
        }
        held.task.cancel()
      }
      current = BackgroundHold(began: began, task: grace)
    }
  }

  /// Drops the hold only while it is still inside the grace. Past it the
  /// clock decides, as in the route: a frozen process never ran its timer, and
  /// that background still left. `force` is for a module that is going away.
  private func endBackgroundHold(force: Bool = false) {
    backgroundHold.withLock { current in
      guard let held = current else { return }
      if !force, ContinuousClock.now - held.began >= Self.backgroundGrace { return }
      held.task.cancel()
      current = nil
    }
  }

  /// Retires the Terminal owner bound to an already ended module admission.
  private static func retireTerminal() -> [String] {
    HomeTerminalAdmission.shared.retireEnded()
  }

  /// A JS owner is an exact non-negative integer within the double range.
  private static func ownerNumber(_ value: Double) -> Int? {
    guard value.isFinite, value.rounded() == value, value >= 0,
      value <= 9_007_199_254_740_992
    else { return nil }
    return Int(value)
  }

  private func setRouteFocus(_ focus: MirrorRouteFocus?, ending id: String? = nil) {
    let retired = routeFocus.withLock { current -> MirrorRouteFocus? in
      guard id == nil || current?.id == id else { return nil }
      let retired = current
      retired?.retire()
      current = focus
      return retired
    }
    Task { @MainActor [weak self] in
      guard let self, self.ownsSession else { return }
      if let retired { self.session.retireRouteFocus(retired) }
      self.session.registerControlFocus(self.routeFocus.withLock { $0 })
    }
  }

  @MainActor
  private func routeAdmission(_ requested: Result<MirrorModuleLifecycle.Admission, MirrorModuleError>)
    throws -> MirrorModuleLifecycle.Admission
  {
    let admission = try requested.get()
    if let failure = admission.failure { throw failure }
    guard MirrorSessionStore.shared.home != nil, ownsSession else { throw MirrorModuleError.notConnected }
    guard UIApplication.shared.applicationState == .active else { throw MirrorModuleError.appBackgrounded }
    return admission
  }

  /// The public error code reaches JavaScript: the `code:` argument is
  /// what Expo 58 infers the rejection code from.
  private func mirrorError(_ error: MirrorModuleError) -> Exception {
    Exception(name: error.code, description: error.message, code: error.code)
  }

  // MARK: - Payloads (the §3 shapes, invariant across devices)

  @MainActor
  private func connectionPayload(_ connection: MirrorSession.Connection) -> [String: Any] {
    var payload: [String: Any]
    switch connection {
    case .idle: return ["phase": "idle"]
    case let .connecting(macId): payload = ["phase": "connecting", "macId": macId]
    case let .connected(macId, macName):
      payload = ["phase": "connected", "macId": macId, "macName": macName]
    case let .reconnecting(macId, attempt):
      payload = ["phase": "reconnecting", "macId": macId, "attempt": attempt]
    case let .closed(macId, reason, message):
      payload = ["phase": "closed", "macId": macId, "reason": reason]
      if let message { payload["message"] = message }
      if reason == "windowClosed", case let .ended(_, owner) = session.share { payload["endedOwner"] = owner }
      return payload
    }
    if let token = session.ownerToken { payload["owner"] = token }
    return payload
  }

  private func sharePayload(_ share: MirrorSession.Share) -> [String: Any] {
    switch share {
    case .none: return ["phase": "none"]
    case let .starting(target): return ["phase": "starting", "target": target]
    case let .sharingScreen(displayId, picture):
      var payload: [String: Any] = [
        "phase": "sharing", "target": "screen",
        "picture": ["width": picture.width, "height": picture.height],
      ]
      if let displayId { payload["displayId"] = displayId }
      return payload
    case let .sharingWindow(app, title, picture):
      return [
        "phase": "sharing", "target": "window", "app": app, "title": title,
        "picture": ["width": picture.width, "height": picture.height],
      ]
    case let .ended(reason, owner): return ["phase": "ended", "reason": reason, "endedOwner": owner]
    }
  }

  /// A JSON value for an optional payload field: null, never omitted, so JS
  /// reads the same shape Android sends.
  private func jsonValue<T>(_ value: T?) -> Any {
    value.map { $0 as Any } ?? NSNull()
  }

  @MainActor
  private func qualityAnswerPayload(_ answer: MirrorSession.MirrorQualityAnswer) -> [String: Any] {
    [
      "field": answer.field.key,
      "requested": jsonValue(answer.requested),
      "applied": answer.applied,
      "settings": hostSettingsPayload(),
    ]
  }

  @MainActor
  private func hostSettingsPayload() -> [String: Any] {
    guard let settings = session.hostSettings else { return ["supported": false] }
    return [
      "supported": true,
      "bitrate": settings.bitrate,
      "maxFPS": settings.maxFPS,
      "captureScale": settings.captureScale,
      "stream": jsonValue(
        settings.stream.map {
          ["width": $0.width, "height": $0.height, "fps": $0.fps, "mbps": $0.mbps]
            as [String: Any]
        }),
      "away": jsonValue(
        settings.away.map {
          [
            "homeBitrate": $0.homeBitrate, "awayBitrate": $0.awayBitrate,
            "thisConnectionAway": $0.thisConnectionAway, "awayRunning": $0.awayRunning,
          ] as [String: Any]
        }),
      "pinnedBitrate": jsonValue(session.qualityPinnedBitrate),
      "pinnedMaxFPS": jsonValue(session.qualityPinnedMaxFPS),
      "pinnedCaptureScale": jsonValue(session.qualityPinnedCaptureScale),
      "pendingBitrate": jsonValue(session.qualityPendingBitrate),
      "pendingMaxFPS": jsonValue(session.qualityPendingMaxFPS),
      "pendingCaptureScale": jsonValue(session.qualityPendingCaptureScale),
      "presets": settings.bitrateChoices(),
      "maxFPSChoices": settings.maxFPSChoices(),
      "captureScaleChoices": settings.captureScaleChoices(),
    ]
  }

  private func sourcesPayload(_ sources: MirrorSession.Sources) -> [String: Any] {
    var screen: [String: Any] = [
      "offered": sources.screenOffered,
      "displays": sources.displays.map { ["id": $0.id, "name": $0.name] as [String: Any] },
      "canControl": sources.canControl,
    ]
    if let displayId = sources.displayId { screen["currentDisplayId"] = displayId }
    if let onlyDisplay = sources.onlyDisplay { screen["onlyDisplay"] = onlyDisplay }
    if let audio = sources.mirrorAudio {
      var mirrorAudio: [String: Any] = [
        "revision": audio.revision, "sound": audio.sound.rawValue, "mic": audio.mic.rawValue,
      ]
      // Another phone can take the microphone: the Mac keeps mic off and says
      // why. Only "replaced" crosses; an absent or other notice stays absent.
      if audio.micNotice == "replaced" { mirrorAudio["micNotice"] = "replaced" }
      screen["mirrorAudio"] = mirrorAudio
    }
    if let control = sources.controlState {
      screen["controlState"] = control
      if let revision = sources.controlRevision { screen["controlRevision"] = revision }
      screen["controlKeyboard"] = sources.controlKeyboard
    }
    if let hold = sources.controlHold { screen["controlHold"] = hold }
    if let spaces = sources.spaces {
      var offer: [String: Any] = [
        "revision": spaces.revision, "current": spaces.current, "ids": spaces.ids,
      ]
      if spaces.consentSwitch { offer["consentSwitch"] = 1 }
      screen["spaces"] = offer
      screen["canSelectSpaces"] = sources.canSelectSpaces
      if let ownership = sources.spacesOwnership { screen["spacesOwnership"] = ownership }
    }
    if let switching = sources.switchingSpace { screen["switchingSpace"] = switching }
    var window: [String: Any] = ["offered": false]
    if let offer = sources.windowOffer {
      // The dedicated v2 request's exact choices, in the shape JS already
      // types: no devicePicker beside them and no second picker.
      window["offer"] = [
        "offerId": offer.offerId,
        "phase": "ready",
        "catalog": "running",
        "page": 0,
        "pageCount": 1,
        "choices": offer.choices.map {
          ["id": $0.id, "app": $0.app, "title": $0.title, "kind": "window"] as [String: Any]
        },
      ] as [String: Any]
    }
    if sources.devicePicker { window["devicePicker"] = true }
    // Why the shared window's picture waits. Absent from a Mac that
    // never sends it, so an older host keeps today's picture.
    if let wait = sources.windowWait { window["wait"] = wait.rawValue }
    var payload: [String: Any] = [
      "screen": screen,
      "window": window,
    ]
    // Only a real advertised version crosses; absence stays absent.
    if let permission = sources.deniedPermission { payload["deniedPermission"] = permission }
    if let hostVersion = sources.hostVersion { payload["hostVersion"] = hostVersion }
    if let unavailable = sources.unavailable { payload["unavailable"] = unavailable }
    return payload
  }

  @MainActor
  private func sendConnection(_ state: MirrorSession.Connection) {
    sendEvent("onConnectionStateChanged", connectionPayload(state))
  }

  private func sendShare(_ state: MirrorSession.Share) {
    sendEvent("onShareStateChanged", sharePayload(state))
  }

  private func sendSources(_ state: MirrorSession.Sources) {
    sendEvent("onSourcesChanged", sourcesPayload(state))
  }

  @MainActor
  private func sendHostSettings() {
    sendEvent("onHostSettingsChanged", hostSettingsPayload())
  }

  @MainActor
  private func sendWindowArtwork(_ artwork: MirrorWindowArtwork) {
    sendEvent("onWindowArtwork", windowArtworkPayload(artwork))
  }

  /// The Mac's text focus: editability and the caret's frame in shared-content
  /// points, never field text. A report that leaves text carries no frame.
  @MainActor
  private func sendTextInputFocus(_ focus: MirrorTextInputFocus) {
    var payload: [String: Any] = ["editable": focus.editable]
    if let frame = focus.frame {
      payload["frame"] = [
        "x": frame.origin.x, "y": frame.origin.y,
        "width": frame.size.width, "height": frame.size.height,
      ]
    }
    sendEvent("onTextInputFocus", payload)
  }

  private func windowArtworkPayload(_ artwork: MirrorWindowArtwork) -> [String: Any] {
    [
      "offerId": artwork.offerId, "choiceId": artwork.choiceId,
      "kind": artwork.kind, "uri": artwork.uri,
    ]
  }

  /// One installed row: its opaque id and name, and the icon as a bounded PNG
  /// data URI only when the Mac sent one.
  private func installedAppPayload(_ app: MirrorInstalledCatalog.App) -> [String: Any] {
    var payload: [String: Any] = ["id": app.id, "app": app.app]
    if let icon = app.iconPNG { payload["icon"] = "data:image/png;base64," + icon }
    return payload
  }
}
