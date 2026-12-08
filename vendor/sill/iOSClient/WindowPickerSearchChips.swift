import Foundation
#if os(iOS)
import SwiftUI
import StreamProtocol
#endif

/// One row the device already holds. The App Windows grid maps each choice into this and asks
/// `WindowPickerLocalFilter` which rows to draw. Typing narrows that list. Search still asks the Mac.
struct WindowPickerSearchRow: Equatable, Identifiable, Sendable {
    var id: String
    var app: String
    var title: String
    var kind: String?
    var appID: String?
}

/// Local filter for the window list already on the device. Chips count windows per app
/// ("All 12", "Safari 3"). A typed query that the Mac has not echoed yet narrows those rows.
/// The same text, once the Mac has echoed it, leaves the Mac's rows alone.
enum WindowPickerLocalFilter {
    struct Chip: Equatable, Identifiable, Sendable {
        /// Nil is All.
        var key: String?
        var name: String
        var count: Int
        var id: String { key ?? "all" }
    }

    struct Result: Equatable, Sendable {
        var chips: [Chip]
        var shown: [WindowPickerSearchRow]
        var noMatch: Bool
        var noMatchTitle: String
    }

    /// Same limits as `WindowPickerState.maxApp`, `maxTitle`, and `WindowPickerMessage.maxQueryBytes`.
    static let maxApp = 128
    static let maxTitle = 256
    static let maxQueryBytes = 128
    static let windowKind = "window"
    static let appKind = "app"
    static let reopenKind = "reopen"

    /// The grid's app key: a reopen row stands alone, a lowercase app id groups the process,
    /// and everything else groups by the app name.
    static func appKey(for row: WindowPickerSearchRow) -> String {
        if row.kind == reopenKind { return "reopen:\(row.id)" }
        if let id = row.appID, isLowercaseUUID(id) { return "id:\(id)" }
        return "name:\(row.app)"
    }

    /// What the device may send on Search. Empty clears the Mac's filter. A newline or a
    /// query over 128 bytes does not.
    static func acceptsDeepSearch(_ query: String) -> Bool {
        query.utf8.count <= maxQueryBytes && bounded(query, limit: maxQueryBytes) == query
    }

    static func apply(rows: [WindowPickerSearchRow], query: String, echoedQuery: String = "",
                      appKey selected: String? = nil) -> Result {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let echoed = echoedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = !typed.isEmpty && typed != echoed
        let indexed = rows.enumerated().map { (offset: $0.offset, row: $0.element) }
        var keep = Set<Int>()
        var counts: [(key: String, name: String, count: Int)] = []
        for group in groups(indexed) {
            let kept = !local || group.name.localizedStandardContains(typed)
                ? group.rows
                : group.rows.filter { visibleTitle($0.row).localizedStandardContains(typed) }
            let windows = kept.reduce(0) { $0 + ($1.row.kind == windowKind ? 1 : 0) }
            if windows > 0 { counts.append((group.key, group.name, windows)) }
            for item in kept { keep.insert(item.offset) }
        }
        counts.sort { lhs, rhs in
            let name = lhs.name.localizedStandardCompare(rhs.name)
            if name == .orderedSame { return lhs.key < rhs.key }
            return name == .orderedAscending
        }
        let known = selected.flatMap { key in counts.contains { $0.key == key } ? key : nil }
        let shown = indexed.compactMap { item -> WindowPickerSearchRow? in
            guard keep.contains(item.offset) else { return nil }
            if let known, appKey(for: item.row) != known { return nil }
            return item.row
        }
        let all = counts.reduce(0) { $0 + $1.count }
        let chips = all == 0 ? [] : [Chip(key: nil, name: "All", count: all)] + counts.map {
            Chip(key: $0.key, name: $0.name, count: $0.count)
        }
        let filtering = local || known != nil || !echoed.isEmpty
        let quoted = local ? typed : echoed
        let title = quoted.isEmpty ? "No windows match" : "No windows match \"\(quoted)\""
        return Result(chips: chips, shown: shown, noMatch: filtering && shown.isEmpty, noMatchTitle: title)
    }

    private struct Group {
        var key: String
        var name: String
        var rows: [(offset: Int, row: WindowPickerSearchRow)]
    }

    private static func groups(_ rows: [(offset: Int, row: WindowPickerSearchRow)]) -> [Group] {
        var order: [String] = []
        var buckets: [String: [(offset: Int, row: WindowPickerSearchRow)]] = [:]
        for item in rows {
            let key = appKey(for: item.row)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
        return order.map { key in
            let grouped = buckets[key] ?? []
            return Group(key: key, name: appName(grouped.first?.row.app ?? ""), rows: grouped)
        }
    }

    private static func appName(_ app: String) -> String {
        let clean = bounded(app, limit: maxApp)
        return clean.isEmpty ? "Mac App" : clean
    }

    /// The title a window row shows. An app row with no window title reads as "Open App".
    static func visibleTitle(_ row: WindowPickerSearchRow) -> String {
        let title = bounded(row.title, limit: maxTitle)
        if title.isEmpty, row.kind == appKind || row.kind == reopenKind { return "Open App" }
        return title.isEmpty ? "Untitled Window" : title
    }

    /// `String.pickerBounded`, so a deep-search query is judged the same way as the wire.
    private static func bounded(_ text: String, limit: Int) -> String {
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .control && !(0x2028...0x202E).contains($0.value)
                && !(0x2066...0x2069).contains($0.value)
        }))
        guard limit > 0 else { return "" }
        guard clean.unicodeScalars.count > limit else { return clean }
        var out = ""
        var used = 0
        for character in clean {
            let size = character.unicodeScalars.count
            guard used + size <= limit - 1 else { break }
            out.append(character)
            used += size
        }
        return out + "…"
    }

    private static func isLowercaseUUID(_ text: String) -> Bool {
        guard text.count == 36, let uuid = UUID(uuidString: text) else { return false }
        return uuid.uuidString.lowercased() == text
    }
}

#if os(iOS)
extension WindowPickerSearchRow {
    init(_ choice: WindowPickerState.Choice) {
        self.init(id: choice.id, app: choice.app, title: choice.title, kind: choice.kind, appID: choice.appID)
    }
}

/// Search field, clear button, per-app chips, and the "No windows match" line.
/// The App Windows grid calls this and draws `WindowPickerLocalFilter.apply`'s `shown` rows.
/// While `noMatch` is true, the grid keeps its own empty catalog hidden.
struct WindowPickerSearchChips: View {
    var rows: [WindowPickerSearchRow]
    @Binding var query: String
    @Binding var appKey: String?
    var echoedQuery: String
    var searchEnabled: Bool = true
    var isBusy: Bool = false
    var onDeepSearch: (String) -> Void

    @FocusState private var searchFocused: Bool
    @State private var problem: String?

    var body: some View {
        let result = WindowPickerLocalFilter.apply(rows: rows, query: query, echoedQuery: echoedQuery, appKey: appKey)
        let selected = effectiveKey(in: result)
        VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
            searchField
            if !result.chips.isEmpty {
                chipRow(result.chips, selected: selected)
            }
            if let problem, !problem.isEmpty {
                Text(problem)
                    .font(.subheadline)
                    .foregroundStyle(Color(hex: AppShareDesign.Neutral.supporting))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if result.noMatch {
                Text(result.noMatchTitle)
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .disabled(isBusy)
        .onAppear { dropStaleChip(result.chips) }
        .onChange(of: query) { _, _ in problem = nil }
        .onChange(of: result.chips.map(\.id)) { _, _ in dropStaleChip(result.chips) }
    }

    private var searchField: some View {
        HStack(spacing: AppShareDesign.Space.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.muted)
                .accessibilityHidden(true)
            TextField(text: $query, prompt: Text("Search apps and windows")
                .foregroundStyle(Color(hex: AppShareDesign.Neutral.supporting))) {
                Text("Search apps and windows")
            }
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.search)
            .focused($searchFocused)
            .onSubmit(submitSearch)
            .frame(minHeight: AppShareDesign.MinTarget.ios)
            .accessibilityLabel("Search apps and windows")
            if !query.isEmpty {
                Button(action: clearSearch) {
                    Image(systemName: "xmark.circle.fill")
                        .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                }
                .accessibilityLabel("Clear search")
            }
            Button(action: submitSearch) {
                Text("Search")
                    .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                    .contentShape(Rectangle())
            }
            .disabled(!searchEnabled)
        }
        .padding(.leading, AppShareDesign.Space.md)
        .padding(.trailing, AppShareDesign.Space.sm)
        .frame(minHeight: AppShareDesign.MinTarget.ios)
        .background(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius).fill(Palette.control))
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
    }

    private func chipRow(_ chips: [WindowPickerLocalFilter.Chip], selected: String?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppShareDesign.Space.sm) {
                ForEach(chips) { chip in
                    let on = chip.key == selected
                    Button {
                        guard appKey != chip.key else { return }
                        appKey = chip.key
                    } label: {
                        HStack(spacing: AppShareDesign.Space.xs) {
                            Text(chip.name)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text("\(chip.count)")
                                .layoutPriority(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, AppShareDesign.Space.md)
                        .frame(maxWidth: 240, minHeight: AppShareDesign.MinTarget.ios)
                        .background(on ? Palette.controlOpen : Palette.bar, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoken(chip))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Apps")
    }

    private func spoken(_ chip: WindowPickerLocalFilter.Chip) -> String {
        let windows = chip.count == 1 ? "window" : "windows"
        if chip.key == nil { return "All apps, \(chip.count) \(windows)" }
        return "Filter by \(chip.name), \(chip.count) \(windows)"
    }

    private func effectiveKey(in result: WindowPickerLocalFilter.Result) -> String? {
        guard let appKey, result.chips.contains(where: { $0.key == appKey }) else { return nil }
        return appKey
    }

    private func dropStaleChip(_ chips: [WindowPickerLocalFilter.Chip]) {
        guard let appKey, !chips.contains(where: { $0.key == appKey }) else { return }
        self.appKey = nil
    }

    private func submitSearch() {
        if query == echoedQuery {
            problem = nil
            searchFocused = false
            return
        }
        guard WindowPickerLocalFilter.acceptsDeepSearch(query) else {
            problem = "Shorten the search and remove any line breaks."
            return
        }
        problem = nil
        searchFocused = false
        onDeepSearch(query)
    }

    private func clearSearch() {
        problem = nil
        let macQuery = !echoedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        query = ""
        searchFocused = false
        if macQuery { onDeepSearch("") }
    }
}
#endif
