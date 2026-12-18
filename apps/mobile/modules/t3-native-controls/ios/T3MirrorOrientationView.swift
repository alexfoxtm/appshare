import ExpoModulesCore
import UIKit

final class T3MirrorOrientationView: ExpoView {
  private static var nextGeneration = 0
  private static let bindings = NSMapTable<UIWindow, Binding>.weakToStrongObjects()

  // Keep the high-water mark even across detach, so an older root cannot reclaim the window.
  private final class Binding {
    var generation = 0
    weak var owner: T3MirrorOrientationView?
    var mirror = false
    var needsRestore = false
  }

  private let generation: Int
  private weak var boundWindow: UIWindow?
  private var revision = -1
  private var mirror = false
  private var restore = MirrorRestoreRetry()
  private var retryToken = 0

  required init(appContext: AppContext? = nil) {
    Self.nextGeneration += 1
    generation = Self.nextGeneration
    super.init(appContext: appContext)
    isUserInteractionEnabled = false
  }

  static func allowsMirror(in window: UIWindow) -> Bool {
    guard let binding = bindings.object(forKey: window) else { return false }
    return binding.mirror && binding.owner?.window === window
  }

  func update(_ snapshot: String) {
    guard let separator = snapshot.firstIndex(of: ":"),
          let next = Int(snapshot[..<separator]), next > revision else { return }
    revision = next
    mirror = snapshot.index(after: separator) != snapshot.endIndex
    reconcile()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    let center = NotificationCenter.default
    center.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
    if let old = boundWindow, old !== window,
       let binding = Self.bindings.object(forKey: old), binding.owner === self {
      binding.owner = nil
      apply(false, to: old, binding: binding)
    }
    boundWindow = window
    guard let window else { return }
    let binding = Self.bindings.object(forKey: window) ?? Binding()
    guard generation >= binding.generation else { return }
    binding.generation = generation
    binding.owner = self
    Self.bindings.setObject(binding, forKey: window)
    center.addObserver(self, selector: #selector(activated), name: UIScene.didActivateNotification, object: nil)
    reconcile()
  }

  @objc private func activated(_ notification: Notification) {
    guard let scene = notification.object as? UIWindowScene, scene === window?.windowScene else { return }
    // A restore interrupted by backgrounding reconciles from a fresh budget.
    restore.activated()
    reconcile()
  }

  private func reconcile() {
    guard let window, let binding = Self.bindings.object(forKey: window),
          binding.owner === self else { return }
    apply(mirror, to: window, binding: binding)
  }

  private func apply(_ focused: Bool, to window: UIWindow, binding: Binding) {
    let exiting = binding.mirror && !focused
    // allowsMirror reads this flag, so it must change even when no request is needed.
    binding.mirror = focused
    // A window that already follows the device (a Duo, or a tablet-sized window) has no
    // portrait lock to lift or restore, so nothing here may request a geometry change for it.
    guard !T3WorkspaceOrientationSubscriber.rotatesFreely(window) else {
      binding.needsRestore = false
      finishRestore()
      return
    }
    if exiting {
      binding.needsRestore = true
      restore.begin()
    }
    if focused {
      binding.needsRestore = false
      finishRestore()
    }
    guard focused || binding.needsRestore, let root = window.rootViewController else { return }
    // The binding outlives view generations, so a fresh owner may inherit the restore.
    if !focused && !restore.isRestoring { restore.begin() }
    root.setNeedsUpdateOfSupportedInterfaceOrientations()
    var top = root
    while let presented = top.presentedViewController { top = presented }
    if top !== root { top.setNeedsUpdateOfSupportedInterfaceOrientations() }

    guard let scene = window.windowScene, scene.activationState == .foregroundActive else { return }
    if let delegate = scene.delegate as? UIWindowSceneDelegate,
       let primary = delegate.window ?? nil, primary !== window { return }
    let mask = ExpoAppDelegateSubscriberManager.application(.shared, supportedInterfaceOrientationsFor: window)
    let bounds = window.bounds
    guard bounds.width > 0, bounds.height > 0, mask.contains(.portrait) else { return }
    if bounds.width <= bounds.height || !mask.isDisjoint(with: .landscape) {
      // Already in an allowed orientation: no restore is owed.
      binding.needsRestore = false
      finishRestore()
      return
    }
    if !focused {
      guard restore.attempt() else { return }
    }
    retryToken += 1
    let token = retryToken
    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
      // The handler only runs on failure; the scheduled check confirms success.
      NSLog("Mirror orientation update declined (%ld)", (error as NSError).code)
    }
    guard !focused else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + MirrorRestoreRetry.interval) { [weak self, weak window] in
      guard let self, let window, self.window === window, token == self.retryToken else { return }
      self.reconcile()
    }
  }

  private func finishRestore() {
    restore.finish()
    retryToken += 1
  }
}
