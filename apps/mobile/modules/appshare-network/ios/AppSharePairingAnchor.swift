import Foundation

@MainActor
protocol PairingWindowedController: AnyObject {
    associatedtype Window: AnyObject
    associatedtype Controller
    var pairingWindow: Window? { get }
    var presentedViewController: Controller? { get }
    var isBeingPresented: Bool { get }
    var isBeingDismissed: Bool { get }
}

@MainActor
enum PairingAnchorResolver {
    static func presenter<T: PairingWindowedController>(from initial: T, in window: T.Window) -> T?
    where T.Controller == T {
        var controller = initial
        while controller.pairingWindow === window, !controller.isBeingPresented, !controller.isBeingDismissed {
            guard let next = controller.presentedViewController else { return controller }
            controller = next
        }
        return nil
    }
}

#if os(iOS)
import ExpoModulesCore
import UIKit

final class AppSharePairingAnchorView: ExpoView {
    func route(copy overrides: [String: String],
               isRegistered: @escaping @MainActor () -> Bool) -> PairingHostRoute {
        guard let window, !window.isHidden, let scene = window.windowScene,
              scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive,
              let initial = owningViewController ?? window.rootViewController,
              let presenter = PairingAnchorResolver.presenter(from: initial, in: window) else {
            return .notPresentable
        }

        var copy = PairingScreenCopy.standard
        copy.applyPresenterCopy(overrides)
        return .ready { model, events in
            AppSharePairingHostController(model: model, copy: copy, anchor: self,
                                          window: window, scene: scene, presenter: presenter,
                                          isAnchorRegistered: isRegistered, events: events)
        }
    }

    var homeDetached: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { homeDetached?() }
    }

    var owningViewController: UIViewController? {
        var responder = next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}

extension UIViewController: PairingWindowedController {
    var pairingWindow: UIWindow? { viewIfLoaded?.window }
}

/// The non-secret token that binds a pairing request to one mounted anchor.
/// JS sets it as the view's `testID`, which Fabric stores in
/// `accessibilityIdentifier`, and sends the same value with `scanAndPair`.
/// It never carries QR content, comparison digits or a route.
enum PairingAnchorMount {
    static func token(of view: AppSharePairingAnchorView) -> String? {
        guard let value = view.accessibilityIdentifier, !value.isEmpty else { return nil }
        return value
    }
}
#endif
