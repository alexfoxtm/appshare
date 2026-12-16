import CoreFoundation
import ExpoModulesCore
import T3TerminalNative
import UIKit

/// `HomeTerminal`: the thin transport owner for one approved local Mac
/// Terminal. The real `T3TerminalView` renders in its native-only mode; this
/// view adds the admission, the private input responder, the dedicated kind
/// 210 session and the wipe/status lifecycle. JavaScript supplies one atomic
/// selection, one atomic style and fixed key identifiers, and hears status.
final class HomeTerminalView: ExpoView {
  let onStatus = EventDispatcher()

  private struct Selection {
    let macId: String
    let revision: String
    let owner: String
  }

  private struct KeyState {
    var sequence: Double = 0
    var modifier: String?
  }

  private struct Style {
    let scheme: String
    let background: String
    let foreground: String
    let muted: String
    let fontFamily: String
    let fontSize: CGFloat
    let themeConfig: String
  }

  private final class WeakView {
    weak var view: HomeTerminalView?
    init(_ view: HomeTerminalView) { self.view = view }
  }

  @MainActor private static var live: [String: WeakView] = [:]
  @MainActor private static var keyState: [String: KeyState] = [:]

  static let allowedKeys: Set<String> = [
    "up", "down", "left", "right", "esc", "cmd", "ctrl", "tab", "clear", "tilde", "pipe",
    "slash", "dash", "keyboard", "paste",
  ]

  private let terminal: T3TerminalView
  private let cover = UIView()
  private let inputResponder = HomeTerminalInputResponder(frame: .zero)
  private var session: HomeTerminalSession?
  private var admitted: HomeTerminalAdmission.Owner?
  private var pending: Selection?
  private var started = false
  private var ended = false
  private var ready = false
  private var rendererReady = false
  private var measuredGrid: (cols: Int, rows: Int)?
  /// The viewport's latest fit, usable or not. A transient one-row layout must
  /// not inherit the last valid grid's admission.
  private var currentFit: (cols: Int, rows: Int)?
  /// The cell height last published to JS; a resize that does not move it
  /// stays quiet.
  private var lastCellHeight: CGFloat?
  private var observers: [NSObjectProtocol] = []
  private weak var boundWindow: UIWindow?
  // A short foreground loss suspends an opened owner; it never restarts it.
  private var suspension = HomeTerminalSuspension()
  private var suspendExpiry: Task<Void, Never>?
  private var wasInputFocused = false
  // An owned confirmation (leave/end Alert) is an app window, not a leave.
  private let confirmation = HomeTerminalConfirmation()
  private var heldFocusLoss = false
  // The paste's own alert (line-break confirmation or the too-long notice).
  // Its hold keeps the bounded foreground loss from running under a pending
  // answer; negative tokens never collide with the JS-owned positive ones.
  private var pasteAlert: UIAlertController?
  private var pasteAlertToken: Double = 0
  // The encoded paste waiting for the app's one active moment after the system
  // paste prompt; never the clipboard text. One-shot: the owned focus return
  // finishes it, and a real loss or a covered viewer drops it.
  private var pendingPaste: (encoded: Data, bracketed: Bool)?
  // The confirmation hold taken across the prompt's read, if it is still held.
  private var pasteReadToken: Double?
  // The grid's one VoiceOver stop, its announcement rate and the pending read.
  private let accessibleGrid = HomeTerminalAccessibleGrid()
  private var announcementGate = HomeTerminalAnnouncementGate()
  private var accessibilityRefresh: DispatchWorkItem?

  deinit {
    suspendExpiry?.cancel()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }

  /// The one atomic selection for this presentation. A later object never
  /// replaces it and never restarts a finished attachment; a different owner
  /// before a claim retires the earlier exact slot instead of reviving it.
  var selection: [String: Any]? {
    didSet {
      guard !ended else { return }
      guard let value = selection, let next = Self.parseSelection(value) else { return }
      if let admitted {
        // Only the exact tuple keeps this presentation. A plain props update
        // never restarts a retired one; there is no prop-based rearming.
        guard next.macId == admitted.macId, next.revision == admitted.revision,
          next.owner == admitted.owner
        else {
          end()
          return
        }
        return
      }
      if let pending, pending.owner != next.owner {
        HomeTerminalAdmission.shared.retire(owner: pending.owner)
        Self.live[pending.owner] = nil
        Self.keyState[pending.owner] = nil
      }
      pending = Selection(macId: next.macId, revision: next.revision, owner: next.owner)
      Self.live[next.owner] = WeakView(self)
      Self.keyState[next.owner] = KeyState()
      mountIfPossible()
    }
  }

  /// One atomic style object for the T3 renderer. An invalid object changes
  /// nothing; a valid one never restarts the terminal or the connection.
  var terminalStyle: [String: Any]? {
    didSet { applyStyle() }
  }

  /// Whether a route currently shows this session. False gates input, IME and
  /// accessibility only: the owner stays admitted, the view stays attached and
  /// the shell keeps running while another route covers it.
  var viewerActive: Bool = true {
    didSet {
      guard viewerActive != oldValue else { return }
      applyViewerActive()
    }
  }

  public required init(appContext: AppContext? = nil) {
    terminal = T3TerminalView(appContext: appContext)
    super.init(appContext: appContext)
    backgroundColor = .black
    clipsToBounds = true

    terminal.translatesAutoresizingMaskIntoConstraints = false
    addSubview(terminal)
    NSLayoutConstraint.activate([
      terminal.leadingAnchor.constraint(equalTo: leadingAnchor),
      terminal.trailingAnchor.constraint(equalTo: trailingAnchor),
      terminal.topAnchor.constraint(equalTo: topAnchor),
      terminal.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    cover.translatesAutoresizingMaskIntoConstraints = false
    cover.backgroundColor = .black
    cover.isHidden = true
    addSubview(cover)
    NSLayoutConstraint.activate([
      cover.leadingAnchor.constraint(equalTo: leadingAnchor),
      cover.trailingAnchor.constraint(equalTo: trailingAnchor),
      cover.topAnchor.constraint(equalTo: topAnchor),
      cover.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    inputResponder.translatesAutoresizingMaskIntoConstraints = false
    // One native user-input path: keyboard, IME commit, delete, hardware and
    // toolbar keys all pass the shared one-shot modifier exactly once.
    inputResponder.onText = { [weak self] text in self?.sendUserText(text) }
    // Cmd+V and the key row's Paste both land here: one native read, one path.
    inputResponder.onPaste = { [weak self] in self?.pasteFromClipboard() }
    inputResponder.isAccessibilityElement = false
    inputResponder.accessibilityElementsHidden = true
    addSubview(inputResponder)
    NSLayoutConstraint.activate([
      inputResponder.trailingAnchor.constraint(equalTo: trailingAnchor),
      inputResponder.bottomAnchor.constraint(equalTo: bottomAnchor),
      inputResponder.widthAnchor.constraint(equalToConstant: 1),
      inputResponder.heightAnchor.constraint(equalToConstant: 1),
    ])

    // The one VoiceOver stop for the grid: it reads the visible lines on
    // demand and its activation reaches the keyboard the hidden responder owns.
    accessibleGrid.translatesAutoresizingMaskIntoConstraints = false
    accessibleGrid.isUserInteractionEnabled = false
    accessibleGrid.accessibilityLabel = "Terminal"
    accessibleGrid.accessibilityHint = "Double-tap to show or hide the keyboard."
    accessibleGrid.accessibilityTraits = .updatesFrequently
    accessibleGrid.isAccessibilityElement = false
    accessibleGrid.text = { [weak self] in
      guard let self, self.accessibilityExposed else { return nil }
      return self.terminal.nativeAccessibilityText()
    }
    accessibleGrid.activate = { [weak self] in self?.activateAccessibility() ?? false }
    addSubview(accessibleGrid)
    NSLayoutConstraint.activate([
      accessibleGrid.leadingAnchor.constraint(equalTo: leadingAnchor),
      accessibleGrid.trailingAnchor.constraint(equalTo: trailingAnchor),
      accessibleGrid.topAnchor.constraint(equalTo: topAnchor),
      accessibleGrid.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    let mode = T3TerminalView.NativeMode(
      // Viewport gesture bytes (a swipe's cursor keys or wheel report) stay
      // protocol-exact; they are not key input and never consume a modifier.
      onInput: { [weak self] data in
        // A covering route turns the viewer off; an ongoing pan must not keep
        // feeding cursor keys or wheel reports to the hidden Mac.
        guard let self, self.viewerActive else { return }
        self.session?.sendInput(data)
      },
      // VT replies are terminal-generated, not user input: they never consume a
      // one-shot modifier, and they stay live while user input is suspended.
      onReply: { [weak self] data in self?.session?.sendReply(data) },
      onResize: { [weak self] cols, rows in self?.rendererResized(cols: cols, rows: rows) },
      onFocusRequest: { [weak self] in self?.focusInput() },
      withSelectionOwner: { [weak self] present in
        guard let self, self.viewerActive, self.ready, !self.suspension.isSuspended,
          self.isAttachedNow, !self.ended, let owner = self.admitted
        else { return }
        _ = HomeTerminalAdmission.shared.deliver(owner) {
          _ = self.inputResponder.resignFirstResponder()
          if !self.ended, self.admitted == owner { present() }
        }
      },
      onSurfaceFailure: { [weak self] in self?.rendererFailed() })
    terminal.enterNativeMode(mode, fontSize: 10.5, fontFamily: "ui-monospace")

    let center = NotificationCenter.default
    observers.append(center.addObserver(
      forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // Synchronous, so the app-switcher snapshot is the opaque cover, not terminal cells.
      MainActor.assumeIsolated {
        guard let self else { return }
        // The system paste prompt and our own alerts both deactivate us while
        // the answer is pending: that loss is owned, not a leave.
        self.loseForeground(ownedConfirmation: self.confirmation.held)
      }
    })
    observers.append(center.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.gainForeground() }
    })
    observers.append(center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // A real background is final, exactly as before.
      MainActor.assumeIsolated { self?.end() }
    })
    observers.append(center.addObserver(
      forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil,
      queue: .main
    ) { [weak self] _ in
      // A locked display is a final exit, never a suspension.
      MainActor.assumeIsolated { self?.end() }
    })
    observers.append(center.addObserver(
      forName: UIWindow.didResignKeyNotification, object: nil, queue: .main
    ) { [weak self] note in
      MainActor.assumeIsolated {
        guard let self, let window = note.object as? UIWindow, window === self.window else { return }
        // A blur owned by our own confirmation dialog is not a leave: the
        // 120s bound must not run out while the answer is still pending.
        self.loseForeground(ownedConfirmation: self.confirmation.held)
      }
    })
    observers.append(center.addObserver(
      forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main
    ) { [weak self] note in
      MainActor.assumeIsolated {
        guard let self, let window = note.object as? UIWindow, window === self.window else { return }
        self.gainForeground()
      }
    })
    observers.append(center.addObserver(
      forName: UIScene.didDisconnectNotification, object: nil, queue: .main
    ) { [weak self] note in
      MainActor.assumeIsolated {
        guard let self, let scene = note.object as? UIScene,
          scene === self.window?.windowScene
        else { return }
        self.end()
      }
    })
    observers.append(center.addObserver(
      forName: UIScene.willDeactivateNotification, object: nil, queue: .main
    ) { [weak self] note in
      // The owning scene can lose foreground while another scene keeps the app
      // active and this window key. A short loss suspends; a real background,
      // a lock and a disconnect still end. A held confirmation (our alert or
      // the system paste prompt) owns the loss.
      MainActor.assumeIsolated {
        guard let self, let scene = note.object as? UIScene,
          scene === self.window?.windowScene
        else { return }
        self.loseForeground(ownedConfirmation: self.confirmation.held)
      }
    })
    observers.append(center.addObserver(
      forName: UIScene.didActivateNotification, object: nil, queue: .main
    ) { [weak self] note in
      // A first mount deferred by a not-yet-active scene may start now; an
      // already ended or started one never restarts.
      MainActor.assumeIsolated {
        guard let self, let scene = note.object as? UIScene,
          scene === self.window?.windowScene
        else { return }
        self.gainForeground()
      }
    })
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      // A real detach is the non-restartable boundary.
      end()
      return
    }
    if let boundWindow, window !== boundWindow {
      // A different window or scene is a new presentation, never a restart.
      end()
      return
    }
    boundWindow = window
    mountIfPossible()
  }

  /// The one admission point. The reservation is claimed only when this view
  /// is actually attached, active, key, visible and measured; a prop update
  /// never consumes it earlier. No later activation or prop revives it.
  func mountIfPossible() {
    guard !started, !ended else { return }
    if admitted == nil {
      guard let pending else { return }
      guard isAttachedNow, !isHidden, alpha > 0, hasUsableLayout, rendererReady,
        hasUsableFit, let grid = measuredGrid, grid.cols >= 2, grid.rows >= 2
      else { return }
      guard let owner = HomeTerminalAdmission.shared.claim(
        owner: pending.owner, macId: pending.macId, revision: pending.revision)
      else {
        failUnclaimed()
        return
      }
      admitted = owner
      self.pending = nil
    }
    guard let admitted,
      HomeTerminalAdmission.shared.isActive(owner: admitted.owner, generation: admitted.generation)
    else {
      // A claim whose admission retired in between is over; never start it.
      // Obscure without re-entering the renderer from its own callback.
      failUnclaimed()
      return
    }
    guard isAttachedNow, !isHidden, alpha > 0, hasUsableLayout, rendererReady,
      hasUsableFit, let grid = measuredGrid, grid.cols >= 2, grid.rows >= 2
    else { return }
    terminal.resumeNativeOutput()
    cover.isHidden = true
    terminal.isHidden = false
    started = true
    updateAccessibility()
    let session = HomeTerminalSession(
      owner: admitted.owner,
      admission: admitted,
      onStatus: { [weak self] payload in
        guard let self else { return }
        if let phase = payload["phase"] as? String {
          switch phase {
          case "ready":
            if !self.ended, !self.suspension.isSuspended {
              self.ready = true
              self.inputResponder.acceptsInput = self.viewerActive
              // T3 focuses on first availability; never before approval.
              self.focusInput()
              // The toolbar's generation starts with this ready presentation.
              self.publishModifier()
              self.updateAccessibility()
            }
          case "ended", "unavailable", "closed", "failed":
            self.end()
          default: break
          }
        }
        self.onStatus(payload)
      },
      onOutput: { [weak self] data in
        guard let self else { return }
        self.terminal.writeNativeOutput(data)
        self.noteAccessibilityOutput()
      },
      isAttached: { [weak self] in self?.isAttachedNow ?? false },
      grid: { [weak self] in self?.measuredGrid ?? (cols: grid.cols, rows: grid.rows) })
    self.session = session
    session.start(macId: admitted.macId, revision: admitted.revision)
  }

  /// Owner-level attachment. The exact window is key, visible, its scene is
  /// foreground active and the app is active. While a bounded suspension holds
  /// the exact owner, the attachment and link stay (output is received under
  /// the opaque cover); start, focus and writes still require the foreground.
  /// A transient zero-sized layout is not owner loss.
  private var isAttachedNow: Bool {
    if suspension.isSuspended {
      guard !suspension.expired(now: HomeTerminalSuspension.now), !isDeviceLocked else {
        return false
      }
      return window != nil && !isHidden && alpha > 0
    }
    return isForegroundAndKey
  }

  private var isForegroundAndKey: Bool {
    guard let window, window.isKeyWindow, !isHidden, alpha > 0,
      window.windowScene?.activationState == .foregroundActive,
      UIApplication.shared.applicationState == .active
    else { return false }
    return true
  }

  private var isDeviceLocked: Bool {
    HomeTerminalSuspension.isLocked(
      protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable)
  }

  private var hasUsableLayout: Bool {
    bounds.width > 0 && bounds.height > 0
  }

  /// Admission needs the current fit, not the last valid grid: a view
  /// measured before its window became key can shrink to one row first.
  private var hasUsableFit: Bool {
    guard let currentFit else { return false }
    return currentFit.cols >= HomeTerminalLimits.minColumns
      && currentFit.rows >= HomeTerminalLimits.minRows
  }

  private func rendererResized(cols: Int, rows: Int) {
    guard !ended else { return }
    // Every report is the current fit, even a transient one-row layout. It
    // never admits and never replaces the grid of an already running session.
    currentFit = (cols: cols, rows: rows)
    // The real cell is a fact of every report, usable or not: a font change
    // that drops the fit below the floor must still reach the mask, or it
    // budgets rows for the old cell and leaves input open.
    publishCellHeightIfChanged()
    guard cols >= HomeTerminalLimits.minColumns, rows >= HomeTerminalLimits.minRows else {
      return
    }
    let next = (
      cols: min(cols, HomeTerminalLimits.maxColumns),
      rows: min(rows, HomeTerminalLimits.maxRows)
    )
    measuredGrid = next
    // The renderer draws exactly the grid the PTY is told about.
    terminal.setNativeSharedGrid(cols: next.cols, rows: next.rows)
    session?.updateGrid(cols: next.cols, rows: next.rows)
    rendererReady = true
    // Retry a first mount deferred by an unusable fit; a started or ended
    // view returns immediately.
    mountIfPossible()
  }

  /// Publishes the renderer's new cell height once, so the mask budgets with
  /// the real cell after a font, scale or fold change.
  private func publishCellHeightIfChanged() {
    let height = terminal.nativeCellHeight
    guard height != lastCellHeight else { return }
    lastCellHeight = height
    publishModifier()
  }

  private func rendererFailed() {
    guard !ended else { return }
    end(.unavailable)
  }

  private func failUnclaimed() {
    cover.isHidden = false
    terminal.isHidden = true
    updateAccessibility()
  }

  /// A short foreground loss of an opened owner: the same claim, attachment
  /// and link stay, input is off and the cells are covered. A repeat never
  /// extends the bound; a lock, a revocation or an unopened owner still ends.
  ///
  /// `ownedConfirmation` marks a window-key loss our own confirmation dialog
  /// caused: the user has not left, so input retires for the dialog's focus but
  /// the bounded suspension never starts under a pending answer.
  private func loseForeground(ownedConfirmation: Bool = false) {
    guard !ended else { return }
    if isDeviceLocked {
      end()
      return
    }
    guard !suspension.isSuspended else { return }
    guard started, ready, let admitted, session != nil,
      HomeTerminalAdmission.shared.isActive(
        owner: admitted.owner, generation: admitted.generation)
    else {
      end()
      return
    }
    if ownedConfirmation {
      heldFocusLoss = true
      wasInputFocused = inputResponder.isFirstResponder
      inputResponder.acceptsInput = false
      _ = inputResponder.resignFirstResponder()
      inputResponder.reset()
      session?.suspendInput()
      if var state = Self.keyState[admitted.owner] {
        state.modifier = nil
        Self.keyState[admitted.owner] = state
      }
      publishModifier()
      // The dialog owns focus: the grid stops being a stop (and is rebased)
      // until the answer returns window key status.
      updateAccessibility()
      return
    }
    heldFocusLoss = false
    // A real loss drops a paste waiting on the prompt: it is one-shot.
    pendingPaste = nil
    releasePasteRead()
    let now = HomeTerminalSuspension.now
    guard suspension.suspend(now: now) else { return }
    // A Select Text sheet or menu is presented outside the cover; dismiss it
    // synchronously so the snapshot and the whole bound show no terminal text.
    terminal.dismissNativeSelection()
    wasInputFocused = inputResponder.isFirstResponder
    inputResponder.acceptsInput = false
    _ = inputResponder.resignFirstResponder()
    inputResponder.reset()
    session?.suspendInput()
    if var state = Self.keyState[admitted.owner] {
      state.modifier = nil
      Self.keyState[admitted.owner] = state
    }
    // The suspension is a new input generation: the toolbar hears it now.
    publishModifier()
    // Opaque cover, never hidden or transparent: the app-switcher snapshot and
    // the whole bound show no terminal cells and accept no touches.
    cover.isHidden = false
    updateAccessibility()
    armSuspendExpiry(remaining: suspension.remaining(now: now))
  }

  /// Revalidates the kept owner before anything types again: the exact claim
  /// must still be held, the attachment and link the same, the scene and app
  /// foreground, the window key, the display unlocked and the bound unexpired.
  private func gainForeground() {
    guard !ended else { return }
    guard suspension.isSuspended else {
      if heldFocusLoss {
        // The owned dialog's blur is over. Restore only on a real key return;
        // a host resume while the dialog still owns the window keeps input retired.
        guard isForegroundAndKey else { return }
        heldFocusLoss = false
        updateAccessibility()
        inputResponder.acceptsInput = viewerActive
        if viewerActive {
          _ = session?.resumeInput()
          if wasInputFocused { focusInput() }
        }
        wasInputFocused = false
        publishModifier()
        // The prompt's one-shot paste belongs to this owned return: finish it
        // here, or drop it, never on a later resume.
        deliverPendingPaste()
        return
      }
      mountIfPossible()
      if ready { focusInput() }
      return
    }
    if isDeviceLocked {
      end()
      return
    }
    // Wait, still suspended and still bounded, until every condition is back.
    guard isForegroundAndKey else { return }
    switch suspension.resume(now: HomeTerminalSuspension.now) {
    case .expired:
      end()
    case .resumed:
      suspendExpiry?.cancel()
      suspendExpiry = nil
      guard let admitted,
        HomeTerminalAdmission.shared.isActive(
          owner: admitted.owner, generation: admitted.generation)
      else {
        end()
        return
      }
      if viewerActive {
        guard session?.resumeInput() == true else {
          end()
          return
        }
      } else {
        // Covered again while away: keep the episode retired until a
        // validated viewer return.
        session?.suspendInput()
      }
      cover.isHidden = true
      updateAccessibility()
      inputResponder.acceptsInput = viewerActive
      if viewerActive, wasInputFocused { focusInput() }
      wasInputFocused = false
      // The resume is a new input generation: the toolbar hears it now.
      publishModifier()
    }
  }

  private func armSuspendExpiry(remaining: TimeInterval) {
    suspendExpiry?.cancel()
    suspendExpiry = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
      guard let self, !self.ended, self.suspension.isSuspended,
        self.suspension.expired(now: HomeTerminalSuspension.now)
      else { return }
      self.end()
    }
  }

  private func end(_ outcome: HomeTerminalSession.Outcome = .closed) {
    guard !ended else { return }
    ended = true
    suspension.clear()
    confirmation.clear()
    // The paste's owned alert never outlives its session.
    pasteAlert?.dismiss(animated: false)
    pasteAlert = nil
    pendingPaste = nil
    pasteReadToken = nil
    heldFocusLoss = false
    suspendExpiry?.cancel()
    suspendExpiry = nil
    // Obscure first: a snapshot taken after this turn sees no terminal cells.
    obscure()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers.removeAll()
    if let session {
      session.end(outcome)
      self.session = nil
    } else if let owner = admitted?.owner ?? pending?.owner {
      // A failure before a session exists still owes the exact owner a final
      // phase; otherwise JS stays on Connecting for a view that never starts.
      onStatus(["owner": owner, "phase": Self.phase(outcome)])
    }
    if let owner = admitted?.owner ?? pending?.owner {
      HomeTerminalAdmission.shared.retire(owner: owner)
      Self.live[owner] = nil
      Self.keyState[owner] = nil
    }
    admitted = nil
    pending = nil
  }

  /// JS cancellation: the module retired the exact slot synchronously; this
  /// ends and wipes the captured view, even before it started. A stale owner
  /// never affects a replacement.
  @MainActor
  static func cancel(owner: String) {
    guard let view = live[owner]?.view else { return }
    view.cancelFromJS()
  }

  @MainActor
  private func cancelFromJS() {
    end()
  }

  /// Exact captured owners only; a delayed cleanup never sweeps a replacement.
  @MainActor
  static func cancel(owners: [String]) {
    for owner in owners { cancel(owner: owner) }
  }

  /// Holds the bounded foreground loss while an owned confirmation owns window
  /// focus. The exact token makes a late release from an older dialog harmless.
  @MainActor
  static func holdConfirmation(owner: String, token: Double, held: Bool) {
    guard let view = live[owner]?.view, !view.ended else { return }
    if held { view.confirmation.hold(token) } else { view.confirmation.release(token) }
  }

  private func obscure() {
    ready = false
    inputResponder.acceptsInput = false
    cover.isHidden = false
    terminal.isHidden = true
    // The wipe also dismisses any native selection owned by this exact view.
    terminal.wipeNativeOutput()
    _ = inputResponder.resignFirstResponder()
    inputResponder.reset()
    updateAccessibility()
  }

  private func focusInput() {
    guard viewerActive, ready, started, !ended, !suspension.isSuspended, isAttachedNow,
      let admitted
    else { return }
    _ = HomeTerminalAdmission.shared.deliver(admitted) {
      _ = inputResponder.becomeFirstResponder()
    }
  }

  /// Input, IME and accessibility follow the viewer, never the session's life.
  /// Nothing here hides, wipes, ends or retires the Terminal.
  private func applyViewerActive() {
    guard !ended else { return }
    terminal.accessibilityElementsHidden = !viewerActive
    if viewerActive {
      // The viewer can return after a suspension resumed while it was away;
      // the kept session takes input again only through the same revalidation.
      let accepting =
        ready && started && !suspension.isSuspended && session?.resumeInput() == true
      inputResponder.acceptsInput = accepting
      if accepting {
        // Never raise the IME here. A mask hides it by gating the viewer, and
        // the hide clears that mask: refocusing would reopen the keyboard and
        // mask again, forever. The keyboard key is the explicit way back.
        // A covering route retired the input episode; this validated return
        // republishes it, with a fresh generation for the toolbar.
        publishModifier()
      }
    } else {
      // A covered viewer drops a paste waiting on the prompt: it may never be
      // delivered into whatever shows next.
      pendingPaste = nil
      releasePasteRead()
      // User bytes queued before the blur still carry the old generation:
      // retire it now so a later return can never deliver them.
      session?.suspendInput()
      inputResponder.acceptsInput = false
      _ = inputResponder.resignFirstResponder()
    }
    updateAccessibility()
  }

  private func toggleKeyboard() {
    guard viewerActive else { return }
    if inputResponder.isFirstResponder {
      _ = inputResponder.resignFirstResponder()
    } else {
      focusInput()
    }
  }

  /// The grid is a VoiceOver stop only while the viewer shows it, the window
  /// is foreground and key, and nothing opaque covers it: a covered, background
  /// or dialog-owned grid is never read.
  private var accessibilityExposed: Bool {
    viewerActive && started && ready && !ended && !suspension.isSuspended
      && !heldFocusLoss && isForegroundAndKey && cover.isHidden && !terminal.isHidden
  }

  private func activateAccessibility() -> Bool {
    guard accessibilityExposed else { return false }
    toggleKeyboard()
    return true
  }

  private func updateAccessibility() {
    let exposed = accessibilityExposed
    accessibleGrid.isAccessibilityElement = exposed
    accessibleGrid.accessibilityElementsHidden = !exposed
    if !exposed {
      accessibilityRefresh?.cancel()
      accessibilityRefresh = nil
    }
    // Output that arrived while covered, or before this screen opened, is never
    // read later: the next announcement starts from the screen as it is now.
    announcementGate.rebase(to: terminal.nativeAccessibilityText() ?? "")
  }

  /// VoiceOver hears new output at a bounded rate; with it off nothing is read.
  private func noteAccessibilityOutput() {
    guard UIAccessibility.isVoiceOverRunning, accessibilityExposed else { return }
    scheduleAccessibilityRefresh(after: 0)
  }

  private func scheduleAccessibilityRefresh(after delay: TimeInterval) {
    guard accessibilityRefresh == nil else { return }
    let refresh = DispatchWorkItem { [weak self] in
      self?.accessibilityRefresh = nil
      self?.refreshAccessibility()
    }
    accessibilityRefresh = refresh
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: refresh)
  }

  private func refreshAccessibility() {
    guard accessibilityExposed, UIAccessibility.isVoiceOverRunning,
      let text = terminal.nativeAccessibilityText()
    else { return }
    let offer = announcementGate.offer(text, at: ProcessInfo.processInfo.systemUptime)
    if let announcement = offer.announcement {
      UIAccessibility.post(notification: .announcement, argument: announcement)
    }
    if let retry = offer.retryAfter {
      scheduleAccessibilityRefresh(after: retry)
    }
  }

  private func publishModifier() {
    guard ready, let owner = admitted?.owner, let input = session?.inputState() else { return }
    let modifier = Self.keyState[owner]?.modifier ?? "none"
    var payload: [String: Any] = [
      "owner": owner, "phase": "ready", "modifier": modifier,
      "input": [
        "state": input.active ? "active" : "suspended",
        "generation": Int(input.generation),
      ],
    ]
    if let cellHeight = terminal.nativeCellHeight {
      payload["cellHeight"] = Double(cellHeight)
      lastCellHeight = cellHeight
    }
    onStatus(payload)
  }

  /// The unmodified sequence for one fixed toolbar key.
  private static func baseKey(_ key: String) -> String? {
    switch key {
    case "up": return "\u{1B}[A"
    case "down": return "\u{1B}[B"
    case "right": return "\u{1B}[C"
    case "left": return "\u{1B}[D"
    case "esc": return "\u{1B}"
    case "tab": return "\t"
    case "tilde": return "~"
    case "pipe": return "|"
    case "slash": return "/"
    case "dash": return "-"
    default: return nil
    }
  }

  /// The one place a one-shot modifier meets user input. `nil` suppresses the
  /// input: Cmd+V means paste, and this terminal never forwards it.
  private static func applyModifier(_ modifier: String, to text: String) -> String? {
    if modifier == "meta", text.lowercased() == "v" { return nil }
    // terminalInput.ts: arrows become CSI 1;<mod> and everything else keeps
    // the Ctrl mapping or takes one Meta ESC prefix.
    if text.count == 3, text.hasPrefix("\u{1B}["), let last = text.last, "ABCD".contains(last) {
      return "\u{1B}[1;\(modifier == "ctrl" ? 5 : 3)\(last)"
    }
    if modifier == "ctrl" { return applyCtrl(text) }
    return "\u{1B}" + text
  }

  /// Keyboard, IME commit, delete, hardware and toolbar input converge here so
  /// an armed modifier is consumed by exactly the next user input. VT replies
  /// use their own sink and never consume one.
  private func sendUserText(_ text: String) {
    guard !ended, !suspension.isSuspended, !text.isEmpty else { return }
    var output = text
    if ready, let owner = admitted?.owner, var state = Self.keyState[owner],
      let modifier = state.modifier
    {
      state.modifier = nil
      Self.keyState[owner] = state
      guard let transformed = Self.applyModifier(modifier, to: text) else {
        // Cmd+V from the soft keyboard is the paste chord, exactly as on the
        // key row and on Android: it never types a literal v.
        publishModifier()
        pasteFromClipboard()
        return
      }
      output = transformed
      publishModifier()
    }
    terminal.revealNativePrompt()
    session?.sendInput(Data(output.utf8))
  }

  // MARK: - Paste

  /// The one native paste path for the key row and hardware Cmd+V. The text is
  /// read on this tap only, encoded by the renderer and handed to the session:
  /// it is never stored, logged or sent to JavaScript. Only the encoded bytes
  /// wait for the system prompt's return, one-shot.
  private func pasteFromClipboard() {
    guard let admitted, session != nil,
      HomeTerminalPaste.allowsInput(
        viewerActive: viewerActive, ready: ready, suspended: suspension.isSuspended,
        attached: isAttachedNow, appActive: UIApplication.shared.applicationState == .active,
        ownerCurrent: HomeTerminalAdmission.shared.isActive(
          owner: admitted.owner, generation: admitted.generation))
    else { return }
    clearArmedModifier()
    // hasStrings first: an empty clipboard does no work and, on iOS, no prompt.
    guard UIPasteboard.general.hasStrings else { return }
    // The system's "Allow Paste?" prompt makes the app inactive for a moment.
    // That one loss is ours, not a leave: the hold keeps it from suspending the
    // session or running the bound, and the owned focus return finishes the
    // paste once.
    pasteAlertToken -= 1
    let readToken = pasteAlertToken
    confirmation.hold(readToken)
    pasteReadToken = readToken
    let text = UIPasteboard.general.string
    if UIApplication.shared.applicationState == .active {
      releasePasteRead()
    }
    guard let text, !text.isEmpty,
      let encoded = terminal.encodeNativePaste(HomeTerminalPaste.normalizedText(text)),
      !encoded.isEmpty
    else {
      // Nothing to deliver (an empty clipboard, or the person said Don't
      // Allow): the hold ends here even if the prompt is still up.
      releasePasteRead()
      return
    }
    let bracketed = HomeTerminalPaste.isBracketed(encoded)
    guard UIApplication.shared.applicationState == .active else {
      // Still inactive after the prompt: the owned return finishes this paste
      // exactly once, or a real loss drops it.
      pendingPaste = (encoded, bracketed)
      return
    }
    finishPaste(encoded, bracketed: bracketed)
  }

  /// The rest of one paste after the clipboard read: the length answer, the
  /// line-break question, then one delivery attempt.
  private func finishPaste(_ encoded: Data, bracketed: Bool) {
    guard let session else { return }
    guard HomeTerminalPaste.admits(
      encodedBytes: encoded.count, pendingInputBytes: session.pendingInputBytes)
    else {
      showPasteNotice("The clipboard is too long to paste.")
      return
    }
    if HomeTerminalPaste.needsConfirmation(bracketed: bracketed, encoded: encoded) {
      presentPasteConfirmation(commands: HomeTerminalPaste.commandsRun(in: encoded)) {
        [weak self] in self?.deliverPaste(encoded, bracketed: bracketed)
      }
    } else {
      deliverPaste(encoded, bracketed: bracketed)
    }
  }

  private func deliverPaste(_ encoded: Data, bracketed: Bool) {
    guard let session else { return }
    switch session.sendPaste(encoded, bracketed: bracketed) {
    case .sent, .refused:
      break
    case .tooLong:
      showPasteNotice("The clipboard is too long to paste.")
    }
  }

  /// Finishes the paste the system prompt interrupted, on the owned return
  /// that follows it: once, and only for the same live presentation.
  private func deliverPendingPaste() {
    guard let paste = pendingPaste else { return }
    pendingPaste = nil
    releasePasteRead()
    guard viewerActive, ready, !suspension.isSuspended, isForegroundAndKey,
      UIApplication.shared.applicationState == .active
    else { return }
    finishPaste(paste.encoded, bracketed: paste.bracketed)
  }

  /// Ends the hold taken across the system paste prompt, if it is still held:
  /// after this, a window loss is a real one again.
  private func releasePasteRead() {
    guard let token = pasteReadToken else { return }
    pasteReadToken = nil
    confirmation.release(token)
  }

  /// A paste is not a key: an armed one-shot modifier is cleared, never applied.
  private func clearArmedModifier() {
    guard let owner = admitted?.owner, var state = Self.keyState[owner],
      state.modifier != nil
    else { return }
    state.modifier = nil
    Self.keyState[owner] = state
    publishModifier()
  }

  /// An owned alert over the Terminal. Its hold keeps the bounded foreground
  /// loss from running out under a pending answer; it shows no clipboard text.
  private func presentPasteAlert(
    title: String, message: String?, confirmTitle: String?, onConfirm: (() -> Void)?
  ) {
    guard let presenter = presentingController() else { return }
    pasteAlertToken -= 1
    let token = pasteAlertToken
    confirmation.hold(token)
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    let release = { [weak self] in
      guard let self else { return }
      self.confirmation.release(token)
      self.pasteAlert = nil
    }
    if let confirmTitle, let onConfirm {
      alert.addAction(UIAlertAction(title: confirmTitle, style: .default) { _ in
        release()
        onConfirm()
      })
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in release() })
    } else {
      alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in release() })
    }
    pasteAlert = alert
    presenter.present(alert, animated: true)
  }

  private func presentPasteConfirmation(commands: Int, onPaste: @escaping () -> Void) {
    let title =
      commands == 1 ? "Paste and run 1 command?" : "Paste and run \(commands) commands?"
    presentPasteAlert(
      title: title,
      message: "Each command runs in the Terminal.",
      confirmTitle: "Paste",
      onConfirm: onPaste)
  }

  private func showPasteNotice(_ message: String) {
    presentPasteAlert(title: message, message: nil, confirmTitle: nil, onConfirm: nil)
  }

  /// The view controller that can present an owned dialog right now, if any.
  private func presentingController() -> UIViewController? {
    var responder: UIResponder? = self
    while let current = responder, !(current is UIViewController) {
      responder = current.next
    }
    guard let presenter = responder as? UIViewController,
      presenter.viewIfLoaded?.window === window,
      presenter.presentedViewController == nil,
      !presenter.isBeingPresented,
      !presenter.isBeingDismissed,
      presenter.transitionCoordinator == nil
    else { return nil }
    return presenter
  }

  private static func applyCtrl(_ input: String) -> String {
    guard let first = input.first else { return input }
    let rest = String(input.dropFirst())
    let lower = String(first).lowercased()
    if lower.count == 1, lower >= "a", lower <= "z", let scalar = lower.unicodeScalars.first,
      let mapped = UnicodeScalar(scalar.value - 96)
    {
      return String(Character(mapped)) + rest
    }
    switch first {
    case "@", " ": return "\u{0}" + rest
    case "[": return "\u{1B}" + rest
    case "\\": return "\u{1C}" + rest
    case "]": return "\u{1D}" + rest
    case "^": return "\u{1E}" + rest
    case "_": return "\u{1F}" + rest
    case "?": return "\u{7F}" + rest
    default: return input
    }
  }

  /// A JS number is a generation only when it is exactly a positive integer.
  private static func exactGeneration(_ value: Double) -> UInt64? {
    guard value.isFinite, value >= 1, value.rounded() == value,
      value <= 9_007_199_254_740_992
    else { return nil }
    return UInt64(value)
  }

  @MainActor
  static func sendKey(
    owner: String, sequence: Double, key: String, generation: Double? = nil
  ) -> Bool {
    let fence: UInt64?
    if let generation {
      // A malformed generation never reaches the fence; it is not a stale one.
      guard let exact = exactGeneration(generation) else { return false }
      fence = exact
    } else {
      // Legacy JS cannot prove it belongs to a resumed presentation.
      fence = nil
    }
    guard sequence.isFinite, sequence > 0, sequence.rounded() == sequence,
      sequence <= 9_007_199_254_740_992, allowedKeys.contains(key),
      let view = live[owner]?.view, !view.ended, view.viewerActive, view.ready,
      !view.suspension.isSuspended, view.isAttachedNow, let claim = view.admitted,
      claim.owner == owner,
      HomeTerminalAdmission.shared.isActive(owner: owner, generation: claim.generation),
      view.session?.allowsToolbar(fence) == true,
      var state = keyState[owner], sequence > state.sequence
    else { return false }
    state.sequence = sequence
    switch key {
    case "cmd", "ctrl":
      let target = key == "cmd" ? "meta" : "ctrl"
      state.modifier = state.modifier == target ? nil : target
      keyState[owner] = state
      view.publishModifier()
      return true
    case "keyboard":
      keyState[owner] = state
      view.toggleKeyboard()
      return true
    case "paste":
      keyState[owner] = state
      view.pasteFromClipboard()
      return true
    case "clear":
      keyState[owner] = state
      // Local scrollback/visible clear only; never a shell command.
      view.terminal.clearNativeOutput()
      return true
    default:
      guard let base = baseKey(key) else { return false }
      keyState[owner] = state
      // The shared path consumes and reports the one-shot modifier exactly once.
      view.sendUserText(base)
      return true
    }
  }

  /// Read-only reconciliation when RN focus and native view events arrive in
  /// a different order. Never opens, resumes or re-arms an attachment.
  @MainActor
  static func inputPresentation(owner: String) -> [String: Any]? {
    guard let view = live[owner]?.view, !view.ended, view.viewerActive, view.ready,
      view.isForegroundAndKey, !view.isDeviceLocked,
      let claim = view.admitted, claim.owner == owner,
      HomeTerminalAdmission.shared.isActive(owner: owner, generation: claim.generation),
      let input = view.session?.currentInteractiveInput()
    else { return nil }
    return [
      "owner": owner,
      "phase": "ready",
      "modifier": keyState[owner]?.modifier ?? "none",
      "input": [
        "state": input.active ? "active" : "suspended",
        "generation": Int(input.generation),
      ],
    ]
  }

  private static func phase(_ outcome: HomeTerminalSession.Outcome) -> String {
    switch outcome {
    case .ended: return "ended"
    case .unavailable: return "unavailable"
    case .closed: return "closed"
    case .failed: return "failed"
    }
  }

  private static func parseSelection(_ value: [String: Any]) -> (macId: String, revision: String, owner: String)? {
    guard value.count == 3, let macId = value["macId"] as? String,
      let revision = value["revision"] as? String, let owner = value["owner"] as? String,
      HomeTerminalAdmission.validToken(owner, maxBytes: 256),
      HomeTerminalAdmission.validToken(macId, maxBytes: 1024),
      HomeTerminalAdmission.validToken(revision, maxBytes: 1024)
    else { return nil }
    return (macId, revision, owner)
  }

  private func applyStyle() {
    guard let value = terminalStyle, let style = Self.parseStyle(value) else { return }
    terminal.applyNativeStyle(
      fontSize: style.fontSize, fontFamily: style.fontFamily, themeConfig: style.themeConfig,
      foreground: style.foreground, background: style.background, muted: style.muted,
      appearanceScheme: style.scheme)
  }

  private static func parseStyle(_ value: [String: Any]) -> Style? {
    guard value.count == 7,
      let scheme = value["appearanceScheme"] as? String, scheme == "light" || scheme == "dark",
      let background = value["backgroundColor"] as? String, isHexColor(background),
      let foreground = value["foregroundColor"] as? String, isHexColor(foreground),
      let muted = value["mutedForegroundColor"] as? String, isHexColor(muted),
      let fontFamily = value["fontFamily"] as? String, !fontFamily.isEmpty, fontFamily.utf8.count <= 256,
      let themeConfig = value["themeConfig"] as? String, themeConfig.utf8.count <= 64 * 1024,
      let rawFontSize = number(value["fontSize"]), rawFontSize.isFinite
    else { return nil }
    // Default 10.5, clamped 6...14, 0.5 steps preserved.
    let fontSize = min(max(rawFontSize, 6), 14)
    guard ((fontSize * 2).rounded() == fontSize * 2) else { return nil }
    return Style(
      scheme: scheme, background: background, foreground: foreground, muted: muted,
      fontFamily: fontFamily, fontSize: fontSize, themeConfig: themeConfig)
  }

  private static func isHexColor(_ value: String) -> Bool {
    guard value.count == 7, value.hasPrefix("#") else { return false }
    return value.dropFirst().allSatisfy { $0.isHexDigit }
  }

  private static func number(_ value: Any?) -> CGFloat? {
    guard let value else { return nil }
    if let number = value as? NSNumber {
      guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
      return CGFloat(number.doubleValue)
    }
    if let number = value as? Double { return CGFloat(number) }
    if let number = value as? Int { return CGFloat(number) }
    return nil
  }
}

/// The private keyboard responder. It is deliberately not a UITextField or
/// UITextView, so the keyboard-controller's focused-text observers have no text
/// to read, while UITextInput still delivers real IME composition. Composition
/// stays in one bounded private buffer and is committed exactly once; the
/// terminal document itself keeps no text.
final class HomeTerminalInputResponder: UIView, UITextInput {
  /// Every committed user input, already in its final terminal encoding.
  var onText: ((String) -> Void)?
  /// A hardware or system paste chord. The owner reads the clipboard itself.
  var onPaste: (() -> Void)?
  /// True only while the native attachment is opened and current.
  var acceptsInput = false {
    didSet {
      if acceptsInput != oldValue, !acceptsInput { discardComposition() }
    }
  }

  private static let maxCompositionUnits = 1024
  private var composed = ""
  private var markedStyle: [NSAttributedString.Key: Any]?
  private weak var inputDelegateStorage: UITextInputDelegate?
  private var selectedOffsets = NSRange(location: 0, length: 0)

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    contentMode = .redraw
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var canBecomeFirstResponder: Bool { acceptsInput }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { discardComposition() }
    return resigned
  }

  // UITextInputTraits: no correction, no smart punctuation, no secure copy path.
  var autocorrectionType: UITextAutocorrectionType = .no
  var autocapitalizationType: UITextAutocapitalizationType = .none
  var spellCheckingType: UITextSpellCheckingType = .no
  var smartDashesType: UITextSmartDashesType = .no
  var smartQuotesType: UITextSmartQuotesType = .no
  var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
  var returnKeyType: UIReturnKeyType = .send
  var enablesReturnKeyAutomatically = false
  var keyboardType: UIKeyboardType = .default
  var keyboardAppearance: UIKeyboardAppearance = .default
  var isSecureTextEntry = false

  // MARK: UIKeyInput

  var hasText: Bool { acceptsInput }

  func insertText(_ text: String) {
    guard acceptsInput, !text.isEmpty else { return }
    if !composed.isEmpty {
      // A commit during composition replaces the whole marked range and is
      // emitted exactly once, through the shared user-input path.
      let committed = (composed as NSString).replacingCharacters(
        in: NSRange(location: 0, length: composed.utf16.count), with: Self.bounded(text))
      discardComposition()
      emitOnce(committed)
      return
    }
    emitOnce(text)
  }

  func deleteBackward() {
    guard acceptsInput else { return }
    if !composed.isEmpty {
      // Edit the marked range at the caret (or the selection), never the
      // document: the resulting text is committed once by unmarkText.
      editMarked(deletionRange(), with: "")
      return
    }
    onText?("\u{7F}")
  }

  // MARK: UITextInput

  var markedTextRange: UITextRange? {
    composed.isEmpty ? nil : HomeTerminalTextRange(start: 0, end: composed.utf16.count)
  }

  var markedTextStyle: [NSAttributedString.Key: Any]? {
    get { markedStyle }
    set { markedStyle = newValue }
  }

  var selectedTextRange: UITextRange? {
    get {
      HomeTerminalTextRange(
        start: selectedOffsets.location, end: selectedOffsets.location + selectedOffsets.length)
    }
    set {
      guard let newValue else {
        selectedOffsets = NSRange(location: 0, length: 0)
        return
      }
      // The caret always stays inside the bounded marked buffer.
      let limit = composed.utf16.count
      let start = min(max(offset(of: newValue.start), 0), limit)
      let end = min(max(offset(of: newValue.end), 0), limit)
      selectedOffsets = NSRange(location: min(start, end), length: abs(end - start))
    }
  }

  func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
    guard acceptsInput, let markedText, !markedText.isEmpty else {
      discardComposition()
      return
    }
    composed = Self.bounded(markedText)
    let location = min(max(selectedRange.location, 0), composed.utf16.count)
    let length = min(max(selectedRange.length, 0), composed.utf16.count - location)
    selectedOffsets = NSRange(location: location, length: length)
  }

  func unmarkText() {
    guard acceptsInput else {
      discardComposition()
      return
    }
    let committed = composed
    discardComposition()
    emitOnce(committed)
  }

  var beginningOfDocument: UITextPosition { HomeTerminalTextPosition(0) }
  var endOfDocument: UITextPosition { HomeTerminalTextPosition(composed.utf16.count) }

  var inputDelegate: UITextInputDelegate? {
    get { inputDelegateStorage }
    set { inputDelegateStorage = newValue }
  }

  var tokenizer: UITextInputTokenizer { UITextInputStringTokenizer(textInput: self) }
  var textInputView: UIView { self }

  func text(in range: UITextRange) -> String? {
    // No document text is readable here, not even the private marked buffer:
    // an observer of this responder can only learn geometry.
    nil
  }

  func replace(_ range: UITextRange, withText text: String) {
    guard acceptsInput else { return }
    guard !composed.isEmpty else {
      insertText(text)
      return
    }
    // Honor the supplied UTF-16 range inside the marked buffer instead of
    // discarding the composition; unmarkText commits the result once.
    let start = offset(of: range.start)
    let end = offset(of: range.end)
    editMarked(NSRange(location: min(start, end), length: abs(end - start)), with: text)
  }

  func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
    let start = offset(of: fromPosition)
    let end = offset(of: toPosition)
    return HomeTerminalTextRange(start: min(start, end), end: max(start, end))
  }

  func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
    let next = self.offset(of: position) + offset
    guard next >= 0, next <= composed.utf16.count else { return nil }
    return HomeTerminalTextPosition(next)
  }

  func position(
    from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int
  ) -> UITextPosition? {
    self.position(from: position, offset: offset)
  }

  func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
    let first = offset(of: position)
    let second = offset(of: other)
    if first == second { return .orderedSame }
    return first < second ? .orderedAscending : .orderedDescending
  }

  func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
    offset(of: toPosition) - offset(of: from)
  }

  func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
    range.end
  }

  func characterRange(
    byExtending position: UITextPosition, in direction: UITextLayoutDirection
  ) -> UITextRange? { nil }

  func baseWritingDirection(
    for position: UITextPosition, in direction: UITextStorageDirection
  ) -> NSWritingDirection { .leftToRight }

  func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

  func firstRect(for range: UITextRange) -> CGRect {
    convert(bounds, to: nil)
  }

  func caretRect(for position: UITextPosition) -> CGRect {
    convert(bounds, to: nil)
  }

  func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }

  func closestPosition(to point: CGPoint) -> UITextPosition? {
    HomeTerminalTextPosition(composed.utf16.count)
  }

  func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
    range.end
  }

  func characterRange(at point: CGPoint) -> UITextRange? { nil }

  func reset() {
    discardComposition()
    selectedOffsets = NSRange(location: 0, length: 0)
  }

  private func discardComposition() {
    composed = ""
    selectedOffsets = NSRange(location: 0, length: 0)
    inputDelegateStorage?.textDidChange(self)
  }

  /// The marked range a delete removes: the selection, or the character
  /// before the caret.
  private func deletionRange() -> NSRange {
    let limit = composed.utf16.count
    let location = min(max(selectedOffsets.location, 0), limit)
    let selection = NSRange(
      location: location, length: min(max(selectedOffsets.length, 0), limit - location))
    let marked = composed as NSString
    if selection.length > 0 { return marked.rangeOfComposedCharacterSequences(for: selection) }
    guard location > 0 else { return NSRange(location: 0, length: 0) }
    return marked.rangeOfComposedCharacterSequence(at: location - 1)
  }

  /// Replace one range of the marked buffer, keeping the caret valid and the
  /// buffer bounded. Nothing is sent until the composition is committed.
  private func editMarked(_ range: NSRange, with text: String) {
    let limit = composed.utf16.count
    let location = min(max(range.location, 0), limit)
    let length = min(max(range.length, 0), limit - location)
    let budget = Self.maxCompositionUnits - (limit - length)
    let replacement = Self.bounded(text, limit: budget)
    composed = (composed as NSString).replacingCharacters(
      in: NSRange(location: location, length: length), with: replacement)
    selectedOffsets = NSRange(
      location: min(location + replacement.utf16.count, composed.utf16.count), length: 0)
    inputDelegateStorage?.textDidChange(self)
  }

  /// Commit exactly one string through the shared user-input path.
  private func emitOnce(_ text: String) {
    let normalized = Self.normalized(text)
    guard !normalized.isEmpty else { return }
    onText?(normalized)
  }

  private static func bounded(
    _ text: String, limit: Int = HomeTerminalInputResponder.maxCompositionUnits
  ) -> String {
    guard limit > 0 else { return "" }
    guard text.utf16.count > limit else { return text }
    var result = ""
    var units = 0
    for character in text {
      let count = String(character).utf16.count
      if units + count > limit { break }
      result.append(character)
      units += count
    }
    return result
  }

  private func offset(of position: UITextPosition) -> Int {
    (position as? HomeTerminalTextPosition)?.offset ?? 0
  }

  private static let hardwareCommands: [UIKeyCommand] = {
    func command(_ input: String, _ modifiers: UIKeyModifierFlags = []) -> UIKeyCommand {
      let command = UIKeyCommand(
        input: input, modifierFlags: modifiers, action: #selector(HomeTerminalInputResponder.hardwareKey(_:)))
      command.wantsPriorityOverSystemBehavior = true
      return command
    }
    func input(_ key: HomeTerminalHardwareKeys.Key) -> String {
      switch key {
      case .up: return UIKeyCommand.inputUpArrow
      case .down: return UIKeyCommand.inputDownArrow
      case .right: return UIKeyCommand.inputRightArrow
      case .left: return UIKeyCommand.inputLeftArrow
      case .tab: return "\t"
      case .escape: return UIKeyCommand.inputEscape
      case .forwardDelete: return "\u{7F}"
      case .character(let character): return String(character)
      }
    }
    func flags(_ modifiers: HomeTerminalHardwareKeys.Modifiers) -> UIKeyModifierFlags {
      var flags: UIKeyModifierFlags = []
      if modifiers.contains(.shift) { flags.insert(.shift) }
      if modifiers.contains(.alternate) { flags.insert(.alternate) }
      if modifiers.contains(.control) { flags.insert(.control) }
      return flags
    }
    var commands = HomeTerminalHardwareKeys.combos.map {
      command(input($0.key), flags($0.modifiers))
    }
    // Cmd+V is paste: capture it so it never inserts a literal v or reaches
    // the host, and let hardwareKey route it to the native paste.
    commands.append(command("v", .command))
    return commands
  }()

  override var keyCommands: [UIKeyCommand]? {
    composed.isEmpty ? Self.hardwareCommands : nil
  }

  /// The key for one delivered command, or nil for an input this table did not
  /// register (a stray edit action, the Cmd+V swallow).
  private static func key(for input: String) -> HomeTerminalHardwareKeys.Key? {
    switch input {
    case UIKeyCommand.inputUpArrow: return .up
    case UIKeyCommand.inputDownArrow: return .down
    case UIKeyCommand.inputRightArrow: return .right
    case UIKeyCommand.inputLeftArrow: return .left
    case UIKeyCommand.inputEscape: return .escape
    case "\t": return .tab
    case "\u{7F}": return .forwardDelete
    default:
      guard input.count == 1, let character = input.first else { return nil }
      return .character(character)
    }
  }

  private static func modifiers(from flags: UIKeyModifierFlags) -> HomeTerminalHardwareKeys.Modifiers {
    var modifiers: HomeTerminalHardwareKeys.Modifiers = []
    if flags.contains(.shift) { modifiers.insert(.shift) }
    if flags.contains(.alternate) { modifiers.insert(.alternate) }
    if flags.contains(.control) { modifiers.insert(.control) }
    return modifiers
  }

  @objc private func hardwareKey(_ command: UIKeyCommand) {
    guard acceptsInput, markedTextRange == nil, let input = command.input else { return }
    // Cmd+V is the one Cmd chord the Terminal claims: it runs the same native
    // paste as the key row. Every other Cmd chord stays with iPadOS and is
    // never encoded as its unmodified key.
    if input == "v", command.modifierFlags.contains(.command) {
      onPaste?()
      return
    }
    guard !command.modifierFlags.contains(.command) else { return }
    guard let key = Self.key(for: input) else { return }
    let combo = HomeTerminalHardwareKeys.Combo(
      key: key, modifiers: Self.modifiers(from: command.modifierFlags))
    guard let sequence = HomeTerminalHardwareKeys.sequence(for: combo) else { return }
    onText?(sequence)
  }

  private static func normalized(_ text: String) -> String {
    text.replacingOccurrences(of: "\r\n", with: "\r")
      .replacingOccurrences(of: "\n", with: "\r")
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    // The responder's own hardware key command must survive this gate; every
    // edit action (paste included) stays blocked, so no text leaves the view.
    if action == #selector(HomeTerminalInputResponder.hardwareKey(_:)) {
      return acceptsInput && markedTextRange == nil
    }
    return false
  }
}

final class HomeTerminalTextPosition: UITextPosition {
  let offset: Int
  init(_ offset: Int) {
    self.offset = offset
    super.init()
  }
}

final class HomeTerminalTextRange: UITextRange {
  private let startOffset: Int
  private let endOffset: Int

  init(start: Int, end: Int) {
    startOffset = min(start, end)
    endOffset = max(start, end)
    super.init()
  }

  override var start: UITextPosition { HomeTerminalTextPosition(startOffset) }
  override var end: UITextPosition { HomeTerminalTextPosition(endOffset) }
  override var isEmpty: Bool { startOffset == endOffset }
}

/// The grid's one VoiceOver stop. Its value is read from the renderer on demand
/// (VoiceOver asks when it focuses), and an activation reaches the keyboard the
/// hidden input responder owns.
private final class HomeTerminalAccessibleGrid: UIView {
  var text: (() -> String?)?
  var activate: (() -> Bool)?

  override var accessibilityValue: String? {
    get { text?().map(HomeTerminalAccessibility.value(from:)) }
    set {}
  }

  override func accessibilityActivate() -> Bool { activate?() ?? false }
}
