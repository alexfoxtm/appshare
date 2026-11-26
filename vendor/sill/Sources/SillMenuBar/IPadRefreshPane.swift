import AppKit
import IPadRefresh
import StreamProtocol
import SwiftUI

/// Settings › iPhone & iPad, live: the controller's page model and actions. It scans for paired
/// devices when the page comes on screen, and on Scan Again; nothing polls.
struct LiveIPadRefreshPane: View {
    let model: AppModel
    var controller: IPadRefreshController { model.ipadRefresh }

    var body: some View {
        IPadRefreshPane(page: controller.page, scanning: controller.scanning, scanProblem: controller.scanProblem,
                        running: controller.running, enabled: controller.enabled, notice: controller.notice,
                        actions: IPadRefreshPane.Actions(scan: controller.scan, choose: controller.choose, setOn: controller.setOn,
                                                         setAuto: controller.setAuto, refreshNow: controller.refreshNow,
                                                         openXcode: Self.openXcode))
            .task(id: model.visibleSettingsTab == .iosDevices) {
                guard model.visibleSettingsTab == .iosDevices else { return }
                controller.scan()
            }
    }

    static func openXcode() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// The page itself, from a PageModel (live, or a preview sample). Developer-certificate mode only:
/// no Apple ID, password or mode anywhere.
struct IPadRefreshPane: View {
    struct Actions {
        var scan: () -> Void = {}
        var choose: (PageModel.Device) -> Void = { _ in }
        var setOn: (Bool) -> Void = { _ in }
        var setAuto: (Bool) -> Void = { _ in }
        var refreshNow: () -> Void = {}
        var openXcode: () -> Void = {}
    }

    let page: PageModel?
    var scanning = false
    var scanProblem: String?
    var running = false
    var enabled = true
    var notice: String?
    var actions = Actions()

    var body: some View {
        Form {
            if !enabled {
                Section {
                    Text("Installing AppShare on iPhone and iPad from this Mac is available in AppShare.app.")
                        .foregroundStyle(AppShareAppearance.secondary)
                }
            } else if let page {
                devicesSection(page)
                if let configured = page.configured { controlSection(page, configured) }
                statusSection(page)
                xcodeSection(page)
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
    }

    // MARK: Devices

    @ViewBuilder private func devicesSection(_ page: PageModel) -> some View {
        Section {
            if let devices = page.devices {
                if devices.isEmpty {
                    Text("No paired iPhone or iPad. Connect one with a cable once and trust this Mac, then Scan Again.")
                        .foregroundStyle(AppShareAppearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(devices, id: \.udid) { device in deviceRow(device, chosen: page.configured?.udid == device.udid) }
            } else if !scanning {
                Text("Scan for the iPhones and iPads paired with this Mac.")
                    .foregroundStyle(AppShareAppearance.secondary)
            }
            if let configured = page.configured, page.devices?.contains(where: { $0.udid == configured.udid }) != true {
                deviceRow(.init(udid: configured.udid, name: configured.name, type: configured.type, developerMode: nil),
                          chosen: true, unseen: page.devices != nil)
            }
            if let scanProblem { Warning("Could not list devices: \(withoutFullStop(scanProblem)).") }
            HStack {
                if scanning {
                    ProgressView().controlSize(.small)
                    Text("Looking for paired devices…").foregroundStyle(AppShareAppearance.secondary)
                }
                Spacer()
                Button(page.devices == nil ? "Scan" : "Scan Again", action: actions.scan)
                    .disabled(scanning)
                    .appShareSecondaryAction()
                    .accessibilityIdentifier("ipad-refresh-scan")
            }
        } header: {
            Text("Paired iPhones and iPads")
        }
    }

    private func deviceRow(_ device: PageModel.Device, chosen: Bool, unseen: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.sm) {
            Image(systemName: device.type == "iPhone" ? "iphone" : "ipad")
                .foregroundStyle(AppShareAppearance.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                Text("\(device.type) · \(device.udid)")
                    .font(.caption.monospaced())
                    .foregroundStyle(AppShareAppearance.secondary)
                    .textSelection(.enabled)
                if device.developerMode == false {
                    Text("Developer Mode is off on this \(device.type).")
                        .font(.caption)
                        .foregroundStyle(AppShareAppearance.secondary)
                }
                if unseen {
                    Text("Not found in the last scan.")
                        .font(.caption)
                        .foregroundStyle(AppShareAppearance.secondary)
                }
            }
            Spacer()
            if chosen {
                Image(systemName: "checkmark")
                    .foregroundStyle(AppShareAppearance.ink)
                    .accessibilityLabel("Chosen")
            } else {
                Button("Choose") { actions.choose(device) }
                    .appShareSecondaryAction()
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: The switches and Refresh now

    @ViewBuilder private func controlSection(_ page: PageModel, _ configured: PageModel.Configured) -> some View {
        Section {
            Toggle("Install and refresh AppShare from this Mac",
                   isOn: Binding(get: { configured.on }, set: { actions.setOn($0) }))
                .accessibilityIdentifier("ipad-refresh-on")
            Toggle("Refresh automatically", isOn: Binding(get: { configured.auto }, set: { actions.setAuto($0) }))
                .disabled(!configured.on)
                .accessibilityIdentifier("ipad-refresh-auto")
            HStack {
                if running || page.refreshing {
                    ProgressView().controlSize(.small)
                    Text("Refreshing…").foregroundStyle(AppShareAppearance.secondary)
                }
                Spacer()
                Button("Refresh Now", action: actions.refreshNow)
                    .disabled(!configured.on || running || page.refreshing || page.stored == nil)
                    .appSharePrimaryAction()
                    .accessibilityIdentifier("ipad-refresh-now")
            }
        } header: {
            Text(configured.name)
        } footer: {
            Footnote("AppShare signs the iPad app with this Mac’s developer certificate. It refreshes automatically when "
                     + "less than \(page.rules.renewWhenLessThanDays) days remain on the profile, and tries again "
                     + "\(page.rules.retryAfterFailureHours) hours after a failure. Refresh Now renews the profile first.")
        }
    }

    // MARK: Status

    @ViewBuilder private func statusSection(_ page: PageModel) -> some View {
        Section {
            if let notice { Warning(notice) }
            if let stored = page.stored {
                detail("Stored app", "\(stored.version) (\(stored.build))" + (stored.stored.map { " · stored \($0.local)" } ?? ""))
            } else {
                Warning(page.storedProblem ?? RefreshEngine.noIPA)
            }
            if let profile = page.profile {
                detail("Profile expires", "\(profile.expiry.local) · \(profile.source)")
            } else if page.configured != nil {
                detail("Profile expires", "No valid profile for this device")
            }
            if let configured = page.configured {
                let next = !configured.on ? "Off" : !configured.auto ? "Refresh automatically is off"
                    : page.nextAutomatic?.local ?? "Not armed"
                detail("Next automatic refresh", next)
            }
            if let retry = page.retryNotBefore { detail("Retry after failure", "Not before \(retry.local)") }
            if let last = page.last {
                detail("Last result", (last.ok ? "Succeeded" : "Failed") + (last.automatic ? " (automatic)" : " (Refresh Now)")
                       + " · \(last.finished.local)")
                Text(last.message)
                    .font(.callout)
                    .foregroundStyle(AppShareAppearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if last.renewal == RenewalOutcome.State.newIdentity.rawValue {
                    // Xcode made a signing certificate: never used or revoked, but the user should look.
                    Warning(last.renewalMessage ?? RenewalOutcome.newIdentityMessage)
                } else if let renewal = last.renewalMessage, !renewal.isEmpty, !last.message.contains(renewal) {
                    Text("Renewal: \(renewal)")
                        .font(.callout)
                        .foregroundStyle(AppShareAppearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("Status")
        }
    }

    @ViewBuilder private func xcodeSection(_ page: PageModel) -> some View {
        let signedOut = page.xcode == .signedOut, missing = page.xcode == .missing
        if signedOut || missing || !page.identity.valid || page.backupPending {
            Section {
                if missing {
                    Warning("Install Xcode to renew profiles. Installs still use a valid cached profile.")
                } else if signedOut {
                    Warning("Sign in to Xcode: Xcode › Settings › Accounts, team \(page.identity.team). "
                            + "Installs still use a valid cached profile.")
                    HStack {
                        Spacer()
                        Button("Open Xcode", action: actions.openXcode).appShareSecondaryAction()
                    }
                }
                if !page.identity.valid {
                    Warning("The developer certificate \(page.identity.sha1.prefix(8))… (team \(page.identity.team)) is not a valid "
                            + "signing identity in this Mac’s keychain.")
                }
                if page.backupPending {
                    Warning("Profiles an interrupted renewal moved aside are put back before the next renewal.")
                }
            } header: {
                Text("Xcode")
            }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .foregroundStyle(AppShareAppearance.secondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Preview samples (-SillRenderPreviews), with a synthetic device

extension IPadRefreshPane {
    struct Sample {
        var name: String
        var page: PageModel
        var running = false
    }

    static func samples(now: Date) -> [Sample] {
        let tz = TimeZone(identifier: "America/New_York") ?? .current
        func at(_ hours: Double) -> PageModel.Moment { .init(now.addingTimeInterval(hours * 3600), timeZone: tz) }
        let udid = "00008142-000000000000001E"
        let device = PageModel.Device(udid: udid, name: "Test iPad", type: "iPad", developerMode: true)
        let phone = PageModel.Device(udid: "00008150-000000000000002F", name: "Test iPhone", type: "iPhone", developerMode: false)
        var base = PageModel(xcode: .signedIn, identity: .init(sha1: IPadRefreshPins.appShare.identity, team: IPadRefreshPins.appShare.team, valid: true),
                             devices: [device, phone],
                             configured: .init(udid: udid, name: device.name, type: "iPad", on: true, auto: true),
                             stored: .init(version: "0.0.1", build: "18", sha256: String(repeating: "7b", count: 32), stored: at(-20)),
                             profile: .init(uuid: "00000000-0000-4000-8000-000000000001", expiry: at(24 * 6), source: "cached Xcode profile"))
        base.armed = .init(source: RefreshScheduler.Source.cached.rawValue, profilesUntil: at(24 * 6), due: at(24 * 3))
        base.nextAutomatic = at(24 * 3)

        var signedOut = base
        signedOut.xcode = .signedOut

        var failed = base
        failed.profile = .init(uuid: "00000000-0000-4000-8000-000000000001", expiry: at(48), source: "install receipt")
        failed.retryNotBefore = at(5)
        failed.nextAutomatic = at(5)
        failed.last = .init(ok: false, automatic: true, started: at(-1), finished: at(-0.98), message: "Unlock the iPad, then Refresh now",
                            renewal: "renewed", renewalMessage: "")

        var noStored = base
        noStored.stored = nil
        noStored.storedProblem = StoredAppError.missing.description

        var refreshing = base
        refreshing.refreshing = true

        var newIdentity = base
        newIdentity.last = .init(ok: true, automatic: false, started: at(-2), finished: at(-1.97),
                                 message: "Installed AppShare 0.0.1 (18) with profile 00000000-0000-4000-8000-000000000001 until "
                                     + "\(at(24 * 6).iso) (cached profile; not renewed)",
                                 renewal: RenewalOutcome.State.newIdentity.rawValue, renewalMessage: RenewalOutcome.newIdentityMessage)

        return [Sample(name: "signedout", page: signedOut), Sample(name: "failed", page: failed),
                Sample(name: "nostored", page: noStored), Sample(name: "refreshing", page: refreshing, running: true),
                Sample(name: "newidentity", page: newIdentity)]
    }
}
