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
            XCTAssertFalse(settings.hasSeenSettings)
            settings.settingsTab = .permissions
            XCTAssertTrue(settings.hasSeenSettings)
            var snapshot = HostStatusSnapshot()
            snapshot.remote = RemoteStatus()
            snapshot.network = .registering
            XCTAssertEqual(PermissionsModel.discovery(snapshot), .checking)
            snapshot.network = .advertising("Fixture")
            XCTAssertEqual(PermissionsModel.discovery(snapshot), .discoverable)
            snapshot.firewall = .blocksAll
            XCTAssertEqual(PermissionsModel.discovery(snapshot), .firewall)
            snapshot.firewall = nil
            snapshot.network = .waiting("fixture")
            XCTAssertEqual(PermissionsModel.discovery(snapshot), .unavailable)
            snapshot.network = .failed("fixture")
            XCTAssertEqual(PermissionsModel.discovery(snapshot), .failed)
            snapshot.remote?.homeDoor = .unavailable("fixture")
            XCTAssertEqual(PermissionsModel.discovery(snapshot), .hostUnavailable)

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
            XCTAssertEqual(fixture.opened.map(\.absoluteString), [PermissionStep.screenRecording.settingsURL],
                           "A timeout is not a refusal and must not repeat setup")

            fixture.outcome = .denied
            settings.askedScreenRecording = false
            fixture.grantOnRequest = true
            model.checkCaptureAccess()
            try await settle(model)
            XCTAssertEqual(fixture.requests, 2)
            XCTAssertEqual(fixture.opened.count, 1)
            XCTAssertFalse(fixture.preflight)
            XCTAssertTrue(model.screenRecording)

            fixture.current = .denied
            model.requestScreenRecording()
            fixture.preflight = true
            fixture.current = .unchecked
            fixture.outcome = .ready(eligibleWindows: 1)
            model.refresh()
            model.checkAfterScreenSetup()
            try await settle(model)
            XCTAssertEqual(model.captureReadiness, .ready(eligibleWindows: 1))
            XCTAssertFalse(model.relaunchSuggested)
            XCTAssertEqual(fixture.requests, 2, "Returning with preflight can verify, never request consent")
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
            fixture.duringProbe = { [weak model] in model?.leaveScreenSetup() }
            model.checkCaptureAccess()
            try await settle(model)
            XCTAssertEqual(fixture.opened, initial, "Leaving the guide during a check cancels follow-up setup")
            XCTAssertFalse(model.relaunchSuggested)

            fixture.duringProbe = nil
            settings.askedScreenRecording = false
            fixture.duringRequest = { [weak fixture] in fixture?.revision = nil }
            model.requestScreenRecording()
            XCTAssertEqual(fixture.requests, 1)
            XCTAssertEqual(fixture.opened, initial)
        }
    }

    /// An install that dismissed the old guided window, in either key it used, counts as seen:
    /// no guide reopens by itself, and an explicit resume still does.
    func testLegacyDismissalsCountAsSeen() throws {
        let suite = "dev.appshare.permission-legacy." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(HostSettings(defaults: defaults).hasSeenSettings)
        defaults.set(["screenRecording"], forKey: "dismissedPermissionSteps")
        XCTAssertTrue(HostSettings(defaults: defaults).hasSeenSettings)
        defaults.removeObject(forKey: "dismissedPermissionSteps")
        defaults.set(true, forKey: "permissionsOnboardingDismissed")
        XCTAssertTrue(HostSettings(defaults: defaults).hasSeenSettings)
        XCTAssertTrue(PermissionChecklist.shouldOnboard(firstUse: false, resume: true, synthetic: false,
                                                       settingsVisible: false))
    }

    /// A grant that arrives while the Permissions pane is open is announced once; a refresh that
    /// reads the same, or a permission taken away, says nothing.
    func testAGrantIsAnnouncedOnce() {
        var before = PermissionChecklist(), after = before
        XCTAssertNil(PermissionsPane.grantAnnouncement(from: before, to: after))
        after.screenRecording = true
        XCTAssertEqual(PermissionsPane.grantAnnouncement(from: before, to: after),
                       "Screen Recording is now allowed.")
        XCTAssertNil(PermissionsPane.grantAnnouncement(from: after, to: after), "said once, not every refresh")
        before = after
        after.accessibility = true
        XCTAssertEqual(PermissionsPane.grantAnnouncement(from: before, to: after),
                       "Accessibility is now allowed.")
        var both = PermissionChecklist()
        both.screenRecording = true
        both.accessibility = true
        XCTAssertEqual(PermissionsPane.grantAnnouncement(from: PermissionChecklist(), to: both),
                       "Screen Recording and Accessibility are now allowed.")
        XCTAssertNil(PermissionsPane.grantAnnouncement(from: both, to: PermissionChecklist()),
                     "a revocation is not a grant")
    }

    /// What the pane shows a second after a successful check ages out (issue #210): while macOS
    /// still preflights true, the permission row keeps "Access granted" and the header keeps Step 3.
    func testAnAgedOutGrantKeepsTheRowAndStepThreeWhilePreflightHolds() {
        var gate = CaptureAccessGate()
        let token = gate.beginProbe(explicit: true)
        XCTAssertTrue(gate.finishProbe(.content(windows: 5), token: token, explicit: true, now: 0))
        gate.setEligible(2, token: token)

        // The pane reads it once a second; 16 s is past the gate's 15 s lifetime.
        let aged = CaptureAccessGate.lifetime + 1
        let readiness = gate.current(preflight: true, now: aged)
        XCTAssertEqual(readiness, .ready(eligibleWindows: 2), "an aged-out ready stays verified")
        XCTAssertEqual(readiness.title, "Access granted", "the row keeps Access granted")

        var checklist = PermissionChecklist()
        checklist.network = .discoverable
        checklist.screenRecording = true
        let step = checklist.viewingStep(captureVerified: readiness.accessGranted)
        XCTAssertEqual(step, .pair, "the checklist keeps its third step")
        XCTAssertEqual(step.header, "Step 3 of 3 · Connect your device", "the header keeps Step 3")

        XCTAssertEqual(gate.current(preflight: false, now: aged), .unchecked,
                       "preflight false still drops the aged-out grant")
        XCTAssertEqual(checklist.viewingStep(captureVerified: false), .capture,
                       "and the header goes back to Step 2")
    }
}
