import Foundation
import SillHostCore
@testable import SillMenuBar
import XCTest

@MainActor
final class ScreenRecordingTests: XCTestCase {
    private final class Fixture {
        var revision: UInt64? = 1
        var preflight = false
        var current = CaptureReadiness.unchecked
        var outcome = CaptureReadiness.ready(eligibleWindows: 0)
        var probes = 0
        var requests = 0
        var grantOnRequest = false
        var opened: [URL] = []
        var duringProbe: (() -> Void)?
        var duringRequest: (() -> Void)?

        @MainActor func model(_ settings: HostSettings) -> PermissionsModel {
            PermissionsModel(settings: settings, checks: .init(
                screenRecording: { _ in self.current.accessGranted || (self.preflight && self.current != .denied) },
                screenPreflight: { self.preflight },
                captureReadiness: { _ in self.current },
                captureProbe: { _ in
                    self.probes += 1
                    self.duringProbe?()
                    self.current = self.outcome
                    return self.outcome
                },
                unlockedRevision: { self.revision },
                requestScreenAccess: {
                    self.requests += 1
                    self.duringRequest?()
                    if self.grantOnRequest {
                        self.outcome = .ready(eligibleWindows: 1)
                    }
                    return self.grantOnRequest
                },
                openSettings: { self.opened.append($0); return true },
                accessibility: { true }, clipboard: { .allowed }, automation: { nil }))
        }
    }

    private func withModel(_ run: (Fixture, HostSettings, PermissionsModel) async throws -> Void) async throws {
        let suite = "dev.appshare.permission-fixture." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = Fixture(), settings = HostSettings(defaults: defaults)
        try await run(fixture, settings, fixture.model(settings))
    }

    private func settle(_ model: PermissionsModel) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while model.captureReadiness == .checking, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertNotEqual(model.captureReadiness, .checking)
    }

    func testExplicitCheckPreservesLiveGrantAndOpensSetupWhenAccessIsLost() async throws {
        try await withModel { fixture, settings, model in
            model.checkCaptureAccess()
            try await settle(model)
            XCTAssertEqual(fixture.probes, 1)
            XCTAssertTrue(model.screenRecording)
            XCTAssertFalse(settings.askedScreenRecording)
            XCTAssertEqual(fixture.requests, 0)
            XCTAssertTrue(fixture.opened.isEmpty)

            fixture.outcome = .unavailable(.timedOut)
            model.checkCaptureAccess()
            try await settle(model)
            XCTAssertTrue(fixture.opened.isEmpty)
            XCTAssertEqual(fixture.requests, 0)

            fixture.outcome = .ready(eligibleWindows: 1)
            model.checkCaptureAccess()
            try await settle(model)
            fixture.outcome = .denied
            model.checkCaptureAccess()
            model.requestScreenRecording()
            try await settle(model)
            XCTAssertTrue(settings.askedScreenRecording)
            XCTAssertEqual(fixture.requests, 1)
            XCTAssertEqual(fixture.opened.map(\.absoluteString), [PermissionStep.screenRecording.settingsURL])
            XCTAssertNotNil(model.screenSetupDetail)

            fixture.outcome = .unavailable(.timedOut)
            model.checkCaptureAccess()
            try await settle(model)
            XCTAssertEqual(fixture.requests, 1)
            XCTAssertEqual(fixture.opened.map(\.absoluteString), Array(repeating: PermissionStep.screenRecording.settingsURL, count: 2))

            settings.askedScreenRecording = false
            fixture.grantOnRequest = true
            model.checkCaptureAccess()
            try await settle(model)
            XCTAssertEqual(fixture.requests, 2)
            XCTAssertEqual(fixture.opened.count, 2)
            XCTAssertFalse(fixture.preflight)
            XCTAssertTrue(model.screenRecording)
        }
    }

    func testIdleReturnAndChangedConsoleCannotPrompt() async throws {
        try await withModel { fixture, settings, model in
            settings.askedScreenRecording = true
            model.requestScreenRecording()
            let initial = fixture.opened
            XCTAssertEqual(initial.count, 1)
            model.checkIdleReadiness()
            model.checkAfterScreenSetup()
            try await settle(model)
            XCTAssertEqual(fixture.probes, 0)
            XCTAssertEqual(fixture.opened, initial)

            fixture.preflight = true
            fixture.outcome = .denied
            model.checkIdleReadiness()
            try await settle(model)
            XCTAssertEqual(fixture.probes, 1)
            XCTAssertEqual(fixture.opened, initial)
            fixture.outcome = .unavailable(.emptyCatalog)
            model.checkCaptureAccess()
            try await settle(model)
            XCTAssertEqual(fixture.opened, initial)
            fixture.preflight = false
            fixture.outcome = .denied
            fixture.duringProbe = { [weak fixture] in fixture?.revision = 2 }
            model.checkCaptureAccess()
            try await settle(model)
            fixture.revision = nil
            model.checkCaptureAccess()
            model.requestScreenRecording()
            try await settle(model)
            XCTAssertEqual(fixture.probes, 3)
            XCTAssertEqual(fixture.requests, 0)
            XCTAssertEqual(fixture.opened, initial)

            fixture.revision = 3
            settings.askedScreenRecording = false
            fixture.duringRequest = { [weak fixture] in fixture?.revision = nil }
            model.requestScreenRecording()
            XCTAssertEqual(fixture.requests, 1)
            XCTAssertEqual(fixture.opened, initial)
        }
    }
}
