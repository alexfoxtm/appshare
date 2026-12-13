import Foundation
import UniformTypeIdentifiers

// These stand-ins only report whether the OS accepted presentation. They cannot open Files.
enum WindowState { case foregroundActive, background }
enum ApplicationState { case active, background }
final class UIApplication {
    static let shared = UIApplication()
    static let didEnterBackgroundNotification = Notification.Name("TestAppLeft")
    static let protectedDataWillBecomeUnavailableNotification = Notification.Name("TestProtected")
    var applicationState = ApplicationState.active
    var isProtectedDataAvailable = true
}
final class UIScene {
    static let didEnterBackgroundNotification = Notification.Name("TestSceneLeft")
    var activationState = WindowState.foregroundActive
}
final class UIWindow { var windowScene: UIScene? = UIScene() }
final class UIView { var window: UIWindow? = UIWindow() }
protocol UIAdaptivePresentationControllerDelegate: AnyObject {}
protocol UIDocumentPickerDelegate: AnyObject {}
final class UIPresentationController {
    weak var delegate: UIAdaptivePresentationControllerDelegate?
}
class UIViewController {
    var viewIfLoaded: UIView? = UIView()
    var isBeingPresented = false
    var isBeingDismissed = false
    var presentedViewController: UIViewController?
    weak var presentingViewController: UIViewController?
    var accepting = false
    var latest: UIDocumentPickerViewController?
    func present(_ view: UIDocumentPickerViewController, animated: Bool, completion: () -> Void) {
        latest = view
        if accepting {
            presentedViewController = view
            view.presentingViewController = self
            completion()
        }
    }
    func dismiss(animated: Bool) {
        presentingViewController?.presentedViewController = nil
        presentingViewController = nil
    }
}
final class UIDocumentPickerViewController: UIViewController {
    weak var delegate: UIDocumentPickerDelegate?
    var allowsMultipleSelection = false
    var shouldShowFileExtensions = false
    var presentationController: UIPresentationController? = UIPresentationController()
    init(forOpeningContentTypes types: [UTType], asCopy: Bool) { precondition(asCopy) }
    init(forExporting urls: [URL], asCopy: Bool) { precondition(asCopy && urls.count == 1) }
}
