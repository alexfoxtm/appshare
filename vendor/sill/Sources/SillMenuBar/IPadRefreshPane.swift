import AppKit
import IPadRefresh
import StreamProtocol
import class SillHostCore.RemoteAccess
import SwiftUI

struct LiveIPadRefreshPane: View {
    let model: AppModel
    var controller: IPadRefreshController { model.ipadRefresh }

    var body: some View {
        IPadRefreshPane(page: controller.page, scanning: controller.scanning, scanProblem: controller.scanProblem,
                        running: controller.running, enabled: controller.enabled, notice: controller.notice,
                        active: controller.activeUDID, queued: controller.queuedUDIDs,
                        actions: .init(scan: { controller.scan() }, add: controller.add,
                                       setOn: controller.setOn, setAuto: controller.setAuto,
                                       refresh: { controller.refresh($0) },
                                       linked: { model.remote?.linkedPairings(matchingAppleUDID: $0) },
                                       remove: { row, confirmed in
                                           controller.remove(row, confirmed: confirmed, remote: model.remote, removeDevice: model.removeDevice)
                                       }, openXcode: Self.openXcode))
            .onChange(of: model.visibleSettingsTab == .iosDevices, initial: true) { _, visible in controller.setVisible(visible) }
            .onDisappear { controller.setVisible(false) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if model.visibleSettingsTab == .iosDevices { controller.becameActive() }
            }
            .onChange(of: model.coordinator?.status.snapshot.devices.count) { _, _ in
                if model.visibleSettingsTab == .iosDevices { controller.becameActive() }
            }
    }

    static func openXcode() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

struct IPadRefreshPane: View {
    struct Actions {
        var scan: () -> Void = {}
        var add: (PageModel.Device) -> Void = { _ in }
        var setOn: (Bool) -> Void = { _ in }
        var setAuto: (Bool) -> Void = { _ in }
        var refresh: ([PageModel.ManagedRow]) -> Void = { _ in }
        var linked: (String) -> RemoteAccess.LinkedPairings? = { _ in nil }
        var remove: (PageModel.ManagedRow, RemoteAccess.LinkedPairings) -> Void = { _, _ in }
        var openXcode: () -> Void = {}
    }

    let page: PageModel?
    var scanning = false
    var scanProblem: String?
    var running = false
    var enabled = true
    var notice: String?
    var active: String?
    var queued: [String] = []
    var actions = Actions()
    /// The "Available to Add" list's open state, until the person opens or closes it: open while
    /// nothing is managed yet (see `disclosureOpen`, SettingsPanes).
    @State private var addExpanded: Bool?
    private struct Removal {
        let row: PageModel.ManagedRow
        let linked: RemoteAccess.LinkedPairings?
        let working: Bool
    }
    @State private var removal: Removal?

    var body: some View {
        Form {
            if !enabled {
                Section { Text("Installing AppShare on iPhone and iPad from this Mac is available in AppShare.app.") }
            } else if let page {
                Section {
                    detail("AppShare on this Mac", "\(AppModel.version) (\(AppModel.build))")
                    Toggle("Install and refresh AppShare from this Mac", isOn: Binding(get: { page.on }, set: actions.setOn))
                        .accessibilityIdentifier("ipad-refresh-on")
                    Toggle("Refresh automatically", isOn: Binding(get: { page.auto }, set: actions.setAuto))
                        .disabled(!page.on).accessibilityIdentifier("ipad-refresh-auto")
                    HStack {
                        if let current = page.managedDevices.first(where: { $0.device.udid == active }) {
                            ProgressView().controlSize(.small)
                            Text("Refreshing \(current.device.name)…").foregroundStyle(AppShareAppearance.secondary)
                        }
                        Spacer()
                        Button("Refresh All") { actions.refresh(page.managedDevices) }
                            .appSharePrimaryAction().disabled(!canRefresh(page) || page.managedDevices.isEmpty)
                            .accessibilityIdentifier("ipad-refresh-all")
                    }
                } footer: {
                    Footnote("Automatic refresh starts \(page.rules.renewWhenLessThanDays) days before a device’s profile expires and retries after \(page.rules.retryAfterFailureHours) hours.")
                }
                if !page.managedDevices.isEmpty {
                    Section("Managed iPhones and iPads") {
                        ForEach(page.managedDevices, id: \.device.udid) { row in deviceRow(row.device, row: row, page: page) }
                    }
                }
                Section {
                    DisclosureGroup(isExpanded: disclosureOpen($addExpanded, while: page.managedDevices.isEmpty)) {
                        let managed = Set(page.managedDevices.map(\.device.udid))
                        let others = (page.devices ?? []).filter { !managed.contains($0.udid) }
                        ForEach(others, id: \.udid) { device in deviceRow(device, row: nil, page: page) }
                        if others.isEmpty && !scanning {
                            Text(page.devices == nil ? "Scan for iPhones and iPads paired with this Mac." : "No other paired iPhones or iPads found.")
                                .foregroundStyle(AppShareAppearance.secondary)
                        }
                        if let scanProblem { Warning("Could not list devices: \(withoutFullStop(scanProblem)).") }
                        HStack {
                            if scanning {
                                ProgressView().controlSize(.small)
                                Text("Scanning…")
                            } else if let time = page.lastScannedAt {
                                Text("Last scanned \(time.local)").font(.caption)
                            }
                            Spacer()
                            Button(page.devices == nil ? "Scan" : "Scan Again", action: actions.scan)
                                .disabled(scanning).appShareSecondaryAction().accessibilityIdentifier("ipad-refresh-scan")
                        }.foregroundStyle(AppShareAppearance.secondary)
                    } label: {
                        Text("Available to Add")
                    }
                }
                Section("Status") {
                    if let notice { Warning(notice) }
                    if let stored = page.stored {
                        let details = "\(stored.version) (\(stored.build))" + (stored.stored.map { " · stored \($0.local)" } ?? "")
                        if let reason = Self.obsoleteReason(stored, rows: page.managedDevices, macVersion: AppModel.version) {
                            DisclosureGroup("Obsolete iPhone & iPad installer") {
                                Text(reason)
                                detail("Stored installer", details)
                            }
                        } else {
                            detail("Stored iPhone & iPad installer", details)
                        }
                    } else {
                        Warning(page.storedProblem ?? RefreshEngine.noIPA)
                    }
                }
                xcodeSection(page)
            } else {
                Section {
                    ProgressView()
                        .accessibilityLabel("Loading iPhone and iPad details")
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .alert("Remove “\(removal?.row.device.name ?? "")”?",
               isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               presenting: removal) { item in
            if let linked = item.linked {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { actions.remove(item.row, linked) }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { item in
            if let linked = item.linked {
                let pairing = linked.grants.isEmpty
                    ? "Any separately paired streaming device can be removed in Settings › Devices."
                    : "This also revokes its linked AppShare pairing on this Mac."
                Text("AppShare will forget this device’s install receipt and refresh schedule. \(pairing) The installed app, shared profiles and Apple pairing stay in place."
                     + (item.working ? " Its active or queued refresh will be cancelled." : ""))
            } else {
                Text("AppShare could not read its linked pairings. Try again when the keychain is available.")
            }
        }
    }

    static func obsoleteReason(_ stored: PageModel.Stored, rows: [PageModel.ManagedRow], macVersion: String) -> String? {
        let live = rows.compactMap { $0.deviceApp }.filter { $0.installed }
        if !live.isEmpty {
            guard let build = Int(stored.build), build > 0,
                  live.allSatisfy({ ($0.build.flatMap(Int.init) ?? 0) > build }) else { return nil }
            return "The stored build is older than the builds reported by the checked devices."
        }
        guard let version = SillVersion(stored.version), let mac = SillVersion(macVersion), version < mac else { return nil }
        return "The stored release is older than AppShare on this Mac."
    }

    private func canRefresh(_ page: PageModel) -> Bool { page.on && page.stored != nil && !running && !page.refreshing }

    private func connection(_ device: PageModel.Device) -> String {
        let label: String
        switch device.connection {
        case .connected: label = "Connected"
        case .available: label = "Available"
        case .unavailable: label = "Offline"
        case .unknown: label = "Connection unknown"
        }
        let transport = device.transport == .wired ? " · USB" : device.transport == .localNetwork ? " · Wi-Fi" : ""
        let mode = device.developerMode.map { $0 ? "enabled" : "off" } ?? "unknown"
        return "\(label)\(transport) · Developer Mode \(mode)"
    }

    private func deviceRow(_ device: PageModel.Device, row: PageModel.ManagedRow?, page: PageModel) -> some View {
        HStack(alignment: .top, spacing: AppShareDesign.Layout.iconGap) {
            Image(systemName: device.type == "iPhone" ? "iphone" : "ipad")
                .foregroundStyle(AppShareAppearance.secondary).frame(width: AppShareDesign.Layout.iconSlot)
            VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                Text(device.name).font(.headline).foregroundStyle(AppShareAppearance.ink)
                Text(device.udid).font(.caption.monospaced()).textSelection(.enabled)
                Text(connection(device)).font(.callout)
                if let row { metadata(row, page: page) }
            }.foregroundStyle(AppShareAppearance.secondary).accessibilityElement(children: .contain)
            Spacer(minLength: AppShareDesign.Space.xs)
            VStack(alignment: .trailing, spacing: AppShareDesign.Space.xs) {
                if let row {
                    let action = row.installed?.installed == false ? "Install" : "Refresh"
                    if active == device.udid { ProgressView().controlSize(.small).accessibilityLabel("Refreshing \(device.name)") }
                    else if queued.contains(device.udid) { Text("Queued").font(.caption) }
                    else {
                        Button(action) { actions.refresh([row]) }.appShareSecondaryAction().disabled(!canRefresh(page))
                            .accessibilityLabel("\(action) \(device.name)").accessibilityIdentifier("ipad-refresh-device-refresh-\(device.udid)")
                    }
                    Button("Remove…") {
                        removal = .init(row: row, linked: actions.linked(device.udid), working: active == device.udid || queued.contains(device.udid))
                    }.appShareSecondaryAction().accessibilityLabel("Remove \(device.name)").accessibilityIdentifier("ipad-refresh-device-remove-\(device.udid)")
                } else {
                    Button("Add") { actions.add(device) }.appShareSecondaryAction()
                        .accessibilityLabel("Add \(device.name)").accessibilityIdentifier("ipad-refresh-device-add-\(device.udid)")
                }
            }.fixedSize(horizontal: true, vertical: false)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("ipad-refresh-row-\(device.udid)")
    }

    @ViewBuilder private func metadata(_ row: PageModel.ManagedRow, page: PageModel) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
            if let app = row.deviceApp {
                let build = app.build.map { " (\($0))" } ?? ""
                let installed = app.installed ? "Installed \(app.version ?? "AppShare")\(build)" : "Not installed"
                Text("\(installed) · \(app.source), \(app.checkedAt.local)")
                if app.installed, let number = app.build.flatMap(Int.init), let staged = page.stored.flatMap({ Int($0.build) }), number < staged {
                    Text("Update available · build \(staged)")
                }
            } else { Text(row.device.connection == .unavailable ? "Installed build not checked while offline" : "Installed build unknown") }
            if let time = row.lastMacInstallTime {
                Text("Last install from this Mac · \(time.local)")
            }
            if let profile = row.profile {
                Text("Profile expires \(profile.expiry.local) · \(profile.source)")
                if let newer = row.newerCachedProfileExpiry { Text("Newer cached profile expires \(newer.local)") }
            } else { Text("No valid profile for this device") }
            if let next = row.nextAutomatic { Text("Next automatic refresh \(next.local)") }
            if let retry = row.retryNotBefore { Text("Retry after \(retry.local)") }
            if let last = row.last {
                let hasNewIdentity = last.renewal == RenewalOutcome.State.newIdentity.rawValue
                if hasNewIdentity {
                    Warning(last.renewalMessage ?? RenewalOutcome.newIdentityMessage)
                }
                DisclosureGroup("Last refresh \(last.ok ? "succeeded" : "failed") · \(last.finished.local)") {
                    Text(last.message).textSelection(.enabled)
                    if !hasNewIdentity, let renewal = last.renewalMessage,
                       !renewal.isEmpty, !last.message.contains(renewal) { Text(renewal) }
                }
            }
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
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

        func rows(_ sample: PageModel) -> PageModel {
            var page = sample
            page.on = true
            page.auto = true
            var ipad = PageModel.ManagedRow(device: device)
            ipad.device.connection = .available; ipad.device.transport = .localNetwork
            ipad.profile = page.profile; ipad.armed = page.armed; ipad.nextAutomatic = page.nextAutomatic
            ipad.last = page.last; ipad.retryNotBefore = page.retryNotBefore
            ipad.installed = .init(installed: true, version: "0.0.1", build: "17", checkedAt: at(-30), source: "last install")
            let duo = PageModel.Device(udid: "00008160-0000000000000003", name: "Test Duo", type: "iPhone", developerMode: nil, connection: .unavailable)
            page.managedDevices = [ipad, .init(device: duo)]
            page.lastScannedAt = at(0)
            return page
        }
        return [Sample(name: "signedout", page: signedOut), Sample(name: "failed", page: failed),
                Sample(name: "nostored", page: noStored), Sample(name: "refreshing", page: refreshing, running: true),
                Sample(name: "newidentity", page: newIdentity)].map { Sample(name: $0.name, page: rows($0.page), running: $0.running) }
    }
}
