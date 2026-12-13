import CoreGraphics
import Foundation
import StreamProtocol

final class FixtureTarget {
    let processIdentifier: pid_t = 42
    var isTerminated = false
}

@MainActor
enum Fixture {
    static let frontmost = FixtureTarget()
    static var post: (CGEvent, pid_t?) -> Void = { _, _ in }
}

@main
struct QuietRelease {
    @MainActor
    static func main() async throws {
        let injector = InputInjector()
        let quietViewer = NSObject()
        let activeViewer = NSObject()
        let quiet = ObjectIdentifier(quietViewer)
        let active = ObjectIdentifier(activeViewer)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let commandUp = InputEvent.key(hidUsage: 0xe3, down: false, modifiers: 0)
        let leftUp = InputEvent.pointer(.leftUp, x: 0.5, y: 0.5)
        let rightUp = InputEvent.pointer(.rightUp, x: 0.5, y: 0.5)
        injector.heardFrom = { $0 == active ? InputInjector.clock() : nil }

        injector.apply(.key(hidUsage: 0xe3, down: true, modifiers: 0), in: bounds, from: quiet)
        injector.apply(.pointer(.leftDown, x: 0.5, y: 0.5), in: bounds, from: quiet)
        injector.apply(.pointer(.rightDown, x: 0.5, y: 0.5), in: bounds, from: active)
        Fixture.frontmost.isTerminated = true

        var commandReleased = false
        var leftReleased = false
        var unexpectedPost = false
        Fixture.post = { event, pid in
            switch event.type {
            case .flagsChanged, .keyUp:
                commandReleased = pid == nil
                    && event.getIntegerValueField(.keyboardEventKeycode) == 55
                    && !event.flags.contains(.maskCommand)
                    && injector.releasesWhatItHolds(commandUp, from: quiet)
            case .leftMouseUp:
                leftReleased = pid == nil && injector.releasesWhatItHolds(leftUp, from: quiet)
            default:
                unexpectedPost = true
            }
        }
        try await Task.sleep(for: .milliseconds(3300))
        Fixture.post = { _, _ in }

        let checks = [
            ("terminated target gets a HID Command up while it is still held", commandReleased),
            ("nil target gets a HID left up while it is still held", leftReleased),
            ("quiet presses are no longer held", !injector.releasesWhatItHolds(commandUp, from: quiet)
                && !injector.releasesWhatItHolds(leftUp, from: quiet)),
            ("only quiet viewer's ups post", !unexpectedPost && injector.releasesWhatItHolds(rightUp, from: active)),
        ]
        injector.releaseAll()
        for (description, passed) in checks {
            print("\(passed ? "PASS" : "FAIL") \(description)")
        }
        if checks.contains(where: { !$0.1 }) { exit(1) }
    }
}
