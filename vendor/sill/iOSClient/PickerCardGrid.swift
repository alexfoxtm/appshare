import SwiftUI
import StreamProtocol

/// Windows are thumbnail cards, one per window. Apps are compact rows: icon, name, window count.
/// A window with no thumbnail is a compact row too. Thumbnails refresh about every 4 seconds
/// while this grid is on screen, from the picker's existing preview path.
/// UI design reference: Porthole by iamngoni (github.com/alexfoxtm/porthole).
struct PickerCardGrid: View {
    @ObservedObject var client: StreamClient
    var inline = false
    var headerHeight: CGFloat = 0
    let close: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.duoEnvironment) private var duoEnvironment
    @ScaledMetric(relativeTo: .body) private var minimumPane: CGFloat = 280
    @State private var segment = PickerCardSegment.windows
    @State private var running: CatalogSnap?
    @State private var installed: CatalogSnap?
    @State private var images: [String: UIImage] = [:]
    @State private var refreshing = false
    @State private var queued = false
    @State private var sawReady = false
    @State private var installedLoaded = false
    @State private var problem: String?

    var body: some View {
        GeometryReader { geometry in
            let posture = DuoPosture.read(geometry, duoEnvironment)
            let bounds = CGRect(origin: .zero, size: geometry.size)
            // The grid is one scrolling column, so it never asks pickerLevels for the
            // two-pane split (regularWidth: false); it only takes the page a fold leaves.
            let levels = posture.pickerLevels(in: geometry.size, regularWidth: false,
                                              headerHeight: headerHeight,
                                              minimumHeight: inline ? 200 : 240,
                                              minimumWidth: 2 * AppShareDesign.Layout.gutter + AppShareDesign.MinTarget.ios,
                                              minimumPane: minimumPane,
                                              gutter: AppShareDesign.Layout.gutter)
            let page = PickerCardMetrics.page(in: bounds, fold: posture.info(in: geometry.size), levels: levels)
            let width = max(0, page.width - PickerCardMetrics.pageInset * 2)
            VStack(alignment: .leading, spacing: 12) {
                header(width: width)
                if client.showsSharedWindowActions {
                    sharedActions
                }
                content(width: width)
            }
            .padding(.horizontal, PickerCardMetrics.pageInset)
            .padding(.top, inline ? max(headerHeight, PickerCardMetrics.inlineHeaderClearance) : 12)
            .padding(.bottom, 12)
            .frame(width: page.width, height: page.height, alignment: .top)
            .clipped()
            .position(x: page.midX, y: page.midY)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(Color.white.opacity(0.95))
        .task { await clock() }
        .onChange(of: segment) { _, _ in
            Task { await refresh() }
        }
        .onChange(of: client.windowPicker) { _, picker in
            note(picker)
        }
        .onChange(of: scenePhase) { _, phase in
            guard inline, phase == .background else { return }
            client.closeWindowPicker()
        }
        .onDisappear {
            if inline { client.closeWindowPicker() }
        }
    }

    private func header(width: CGFloat) -> some View {
        HStack(spacing: 12) {
            segmentSwitch
            if !inline {
                Button("Cancel", action: close)
                    .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            Button(PickerCardBoard.refreshLabel) {
                Task { await refresh() }
            }
            .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .semibold))
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel(PickerCardBoard.refreshLabel)
        }
        .frame(maxWidth: width, alignment: .leading)
    }

    private var segmentSwitch: some View {
        HStack(spacing: 4) {
            segmentButton(.windows, PickerCardBoard.windowsLabel)
            segmentButton(.apps, PickerCardBoard.appsLabel)
        }
        .padding(4)
        .background(Color(hex: 0x0A0A0C).opacity(0.45), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Windows or Apps")
    }

    private func segmentButton(_ item: PickerCardSegment, _ title: String) -> some View {
        let on = segment == item
        return Button {
            segment = item
        } label: {
            Text(title)
                .font(.system(size: PickerCardMetrics.titlePointSize, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: CGFloat(AppShareDesign.MinTarget.ios))
                .foregroundStyle(Color.white.opacity(on ? 0.95 : 0.36))
                .background(on ? Color(hex: 0x78A8FF).opacity(0.28) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var sharedActions: some View {
        HStack(spacing: 8) {
            actionButton(PickerCardBoard.closeWindowLabel, quit: false)
            actionButton(PickerCardBoard.quitAppLabel, quit: true)
        }
    }

    private func actionButton(_ title: String, quit: Bool) -> some View {
        Button(title) { sharedAction(quit: quit) }
            .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(quit ? Color(hex: 0xFFB4AB) : Color.white.opacity(0.95))
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .buttonStyle(.plain)
    }

    @ViewBuilder private func content(width: CGFloat) -> some View {
        if let problem, running == nil, installed == nil {
            status(problem, empty: false)
        } else if !sawReady, running == nil, installed == nil {
            status(segment == .windows ? "Loading windows…" : "Loading apps…", empty: false, busy: true)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let problem {
                        Text(problem)
                            .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.36))
                    }
                    ForEach(board) { section in
                        sectionView(section, width: width)
                    }
                }
                .padding(.bottom, 24)
            }
        }
    }

    private var board: [PickerCardSection] {
        PickerCardBoard.sections(segment: segment, running: running?.items ?? [], installed: installed?.items ?? [])
    }

    @ViewBuilder private func sectionView(_ section: PickerCardSection, width: CGFloat) -> some View {
        let cardColumns = PickerCardMetrics.columns(for: width)
        let rowColumns = PickerCardMetrics.rowColumns(for: width)
        VStack(alignment: .leading, spacing: 8) {
            if section.kind != .windows {
                Text(section.title)
                    .font(.system(size: PickerCardMetrics.sectionPointSize, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.36))
                    .accessibilityAddTraits(.isHeader)
            }
            if section.items.isEmpty {
                emptyCopy(section)
            } else {
                let windows = section.kind == .windows
                VStack(alignment: .leading, spacing: PickerCardMetrics.gridGap) {
                    ForEach(runs(section.items, windows: windows)) { run in
                        switch run.kind {
                        case .cards(let items):
                            LazyVGrid(columns: gridColumns(cardColumns),
                                      spacing: PickerCardMetrics.gridGap) {
                                ForEach(items) { item in
                                    windowCard(item, installedCatalog: section.kind == .allApps)
                                }
                            }
                        case .rows(let items):
                            LazyVGrid(columns: gridColumns(rowColumns),
                                      spacing: PickerCardMetrics.gridGap) {
                                ForEach(items) { item in
                                    compactRow(item, installedCatalog: section.kind == .allApps)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: width, alignment: .leading)
    }

    private func gridColumns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: PickerCardMetrics.gridGap), count: max(1, count))
    }

    private struct PickerRun: Identifiable {
        enum Kind {
            case cards([PickerCardItem])
            case rows([PickerCardItem])
        }
        var id: String
        var kind: Kind
    }

    private func runs(_ items: [PickerCardItem], windows: Bool) -> [PickerRun] {
        var out: [PickerRun] = []
        var cards: [PickerCardItem] = []
        var rows: [PickerCardItem] = []
        func flushCards() {
            guard !cards.isEmpty else { return }
            out.append(PickerRun(id: "c:" + cards.map(\.id).joined(separator: ","), kind: .cards(cards)))
            cards = []
        }
        func flushRows() {
            guard !rows.isEmpty else { return }
            out.append(PickerRun(id: "r:" + rows.map(\.id).joined(separator: ","), kind: .rows(rows)))
            rows = []
        }
        for item in items {
            let card = windows && PickerCardBoard.placement(
                segment: .windows, isWindow: item.isWindow, hasThumbnail: picture(for: item) != nil
            ) == .windowCard
            if card {
                flushRows()
                cards.append(item)
            } else {
                flushCards()
                rows.append(item)
            }
        }
        flushCards()
        flushRows()
        return out
    }

    @ViewBuilder private func emptyCopy(_ section: PickerCardSection) -> some View {
        switch section.kind {
        case .windows:
            status(PickerCardBoard.emptyWindowsTitle, detail: PickerCardBoard.emptyWindowsDetail, empty: true)
        case .openNow:
            Text(running == nil ? "Loading apps…" : PickerCardBoard.emptyOpenNow)
                .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.36))
        case .allApps:
            if installedLoaded {
                status(PickerCardBoard.emptyAppsTitle, empty: true)
            } else {
                status("Loading apps…", empty: false, busy: true)
            }
        }
    }

    private func status(_ title: String, detail: String? = nil, empty: Bool, busy: Bool = false) -> some View {
        VStack(spacing: 8) {
            if busy { ProgressView().tint(.white) }
            Text(title)
                .font(.system(size: PickerCardMetrics.titlePointSize, weight: .semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.36))
                    .multilineTextAlignment(.center)
            }
            if empty {
                Button(PickerCardBoard.refreshLabel) { Task { await refresh() } }
                    .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func windowCard(_ item: PickerCardItem, installedCatalog: Bool) -> some View {
        Button {
            Task { await activate(item, allApps: installedCatalog) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if let image = picture(for: item) {
                    Color.clear
                        .aspectRatio(PickerCardMetrics.thumbnailAspect, contentMode: .fit)
                        .overlay { Image(uiImage: image).resizable().scaledToFill() }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(PickerCardBoard.rowTitle(item, segment: .windows))
                        .font(.system(size: PickerCardMetrics.titlePointSize, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let marker = PickerCardBoard.marker(detail: item.detail) {
                        markerPill(marker)
                    }
                }
                Text(PickerCardBoard.rowDetail(item, segment: .windows))
                    .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.36))
                    .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: PickerCardMetrics.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: PickerCardMetrics.cardRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(spoken(item, segment: .windows)))
    }

    private func compactRow(_ item: PickerCardItem, installedCatalog: Bool) -> some View {
        let detail = PickerCardBoard.rowDetail(item, segment: segment)
        return Button {
            Task { await activate(item, allApps: installedCatalog) }
        } label: {
            HStack(spacing: 10) {
                PickerCardIcon(encoded: item.iconPNG)
                VStack(alignment: .leading, spacing: 1) {
                    Text(PickerCardBoard.rowTitle(item, segment: segment))
                        .font(.system(size: PickerCardMetrics.titlePointSize, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: PickerCardMetrics.subtitlePointSize, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.36))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if segment == .windows, let marker = PickerCardBoard.marker(detail: item.detail) {
                    markerPill(marker)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(spoken(item, segment: segment)))
    }

    private func markerPill(_ marker: PickerCardMarker) -> some View {
        Text(marker.rawValue)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.95))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.14), in: Capsule())
    }

    private func spoken(_ item: PickerCardItem, segment: PickerCardSegment) -> String {
        let title = PickerCardBoard.rowTitle(item, segment: segment)
        let detail = PickerCardBoard.rowDetail(item, segment: segment)
        let marker = segment == .windows ? PickerCardBoard.marker(detail: item.detail)?.rawValue : nil
        return [title, detail, marker].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func picture(for item: PickerCardItem) -> UIImage? {
        // The choice id is exact; a name and title can belong to two windows.
        if let current = client.pickerPreviews[item.id] { return current }
        if let live = sessionImage(item) { return live }
        return images[item.imageKey]
    }

    private func sessionImage(_ item: PickerCardItem) -> UIImage? {
        guard item.isWindow else { return nil }
        let matches = client.windows.filter {
            SafeText.label($0.appName, limit: WindowPickerState.maxApp) == item.app
                && SafeText.label($0.title, limit: WindowPickerState.maxTitle) == item.title
        }
        // Two windows of one app can share a title; then neither owns this picture.
        guard matches.count == 1, let window = matches.first else { return nil }
        return client.scopedThumbnails[window.id] ?? client.thumbnails[window.id]
    }

    private func clock() async {
        var last: Date?
        while !Task.isCancelled {
            let now = Date()
            if PickerCardMetrics.shouldRefresh(visible: true, sceneActive: scenePhase == .active, now: now, last: last) {
                await refresh()
                last = Date()
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func refresh() async {
        guard scenePhase == .active else { return }
        if refreshing {
            queued = true
            return
        }
        refreshing = true
        let apps = segment == .apps
        await load(allApps: false, previews: !apps)
        if !Task.isCancelled, segment == .apps {
            await load(allApps: true, previews: false)
        }
        refreshing = false
        if queued {
            queued = false
            await refresh()
        }
    }

    private func load(allApps: Bool, previews: Bool) async {
        captureImages()
        let started = await client.requestWindowChoices(allApps: allApps, showPreviews: previews)
        guard !Task.isCancelled else { return }
        guard started else {
            if running == nil, installed == nil {
                problem = "The connection is busy. Try again."
            }
            return
        }
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if Task.isCancelled { return }
            if let picker = client.windowPicker, picker.state == .ready,
               (picker.catalog == WindowPickerState.installedCatalog) == allApps {
                note(picker)
                captureImages()
                return
            }
            if client.windowPicker?.state == .denied {
                note(client.windowPicker)
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if running == nil, installed == nil {
            problem = "The Mac hasn’t returned its app list yet. Try again."
        }
    }

    private func note(_ picker: WindowPickerState?) {
        guard let picker else { return }
        if picker.state == .ready, let offer = picker.offer {
            sawReady = true
            problem = nil
            let items = (picker.choices ?? []).map(PickerCardItem.init)
            let snap = CatalogSnap(offer: offer, items: items)
            if picker.catalog == WindowPickerState.installedCatalog {
                installed = snap
                installedLoaded = true
            } else {
                running = snap
            }
            return
        }
        if picker.state == .denied {
            let note = picker.note.map { SafeText.label($0, limit: WindowPickerState.maxNote) } ?? ""
            problem = note.isEmpty ? "The Mac didn’t provide its app list." : note
        }
    }

    private func captureImages() {
        guard let choices = client.windowPicker?.choices else { return }
        let items = choices.map(PickerCardItem.init)
        let unique = PickerCardBoard.uniqueImageKeys(items)
        var next = images
        for (choice, item) in zip(choices, items) {
            if let image = client.pickerPreviews[choice.id] {
                next[item.imageKey] = image
            }
        }
        // A shared key would show one window's picture on its same-titled twin.
        for key in Set(items.map(\.imageKey)).subtracting(unique) { next[key] = nil }
        images = next
    }

    private func activate(_ item: PickerCardItem, allApps: Bool) async {
        let rank = equalRank(item, allApps: allApps)
        if choose(item, allApps: allApps) { return }
        await load(allApps: allApps, previews: !allApps && item.isWindow)
        if choose(item, allApps: allApps, matchKey: item.imageKey, rank: rank) { return }
        problem = "The app list changed or the connection is busy. Try again."
    }

    /// Where the tapped card sits among the cards that share its picture key.
    /// Two windows of one app can share it, and a retry must reopen the same one.
    private func equalRank(_ item: PickerCardItem, allApps: Bool) -> Int? {
        let items = (allApps ? installed : running)?.items ?? []
        let same = items.filter { $0.imageKey == item.imageKey }
        return same.firstIndex { $0.id == item.id }
    }

    private func choose(_ item: PickerCardItem, allApps: Bool, matchKey: String? = nil, rank: Int? = nil) -> Bool {
        guard let picker = client.windowPicker, picker.state == .ready, let offer = picker.offer,
              (picker.catalog == WindowPickerState.installedCatalog) == allApps else { return false }
        let choices = picker.choices ?? []
        let match: WindowPickerState.Choice?
        if let matchKey {
            let items = choices.map(PickerCardItem.init)
            match = PickerCardBoard.retryIndex(items, key: matchKey, rank: rank).map { choices[$0] }
        } else {
            match = choices.first { $0.id == item.id }
        }
        guard let match else { return false }
        if client.chooseWindow(offer: offer, id: match.id) {
            close()
            return true
        }
        return false
    }

    private func sharedAction(quit: Bool) {
        guard case .window(let id) = client.active else { return }
        client.requestSharedWindowAction(quit: quit, owner: client.connection, scope: client.scopedWindowSwitch, windowID: id)
    }
}

private struct CatalogSnap {
    var offer: String
    var items: [PickerCardItem]
}

extension PickerCardItem {
    init(_ choice: WindowPickerState.Choice) {
        id = choice.id
        app = SafeText.label(choice.app, limit: WindowPickerState.maxApp)
        let rawTitle = SafeText.label(choice.title, limit: WindowPickerState.maxTitle)
        title = rawTitle
        kind = choice.kind
        detail = choice.detail.map { SafeText.label($0, limit: WindowPickerState.maxDetail) }
        bundleID = choice.bundleID
        appID = choice.appID
        iconPNG = choice.iconPNG
        virtualDesktop = choice.virtualDesktop
    }
}

private struct PickerCardIcon: View {
    let encoded: String?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 28, height: 28)
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.36))
                    .frame(width: 28, height: 28)
            }
        }
        .task(id: encoded) { image = Self.decode(encoded) }
    }

    private static func decode(_ encoded: String?) -> UIImage? {
        guard let encoded, let png = WindowPickerIcon.png(encoded) else { return nil }
        return UIImage(data: png)
    }
}
