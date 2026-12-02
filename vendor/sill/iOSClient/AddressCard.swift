import SwiftUI
import StreamProtocol

/// Add a Local Address (adapted from Sill #446 to AppShare's LAN-only direct policy): a saved
/// Mac's menu unfolds this card in the connect screen's column in place of the rows. One field, no
/// code: the dial stays pinned to the record's existing key, so the address only has to reach the
/// Mac on the local network when Bonjour misses it (StreamClient.addTypedAddress). Problems and
/// the added line show inline, never in an alert.
struct AddressCard: View {
    @ObservedObject var client: StreamClient
    let layout: ConnectLayout
    /// The saved Mac the address is for.
    let mac: SavedMac
    let pairing: SavedMacPairing
    /// The disambiguated display name shown in the chooser ("Mac mini" or "Mac mini (2)").
    let macName: String
    /// Folds the card back (Cancel, Done, Esc, the VoiceOver escape gesture).
    let close: () -> Void
    /// A field has the keyboard: the column collapses its words to one line on compact screens.
    @Binding var editing: Bool

    @State private var address = ""
    @State private var problem: AddressProblem?
    /// The address as typed, once added: the checkmark line, the field gone.
    @State private var added: String?
    @FocusState private var focus: Field?
    enum Field: Hashable { case address }

    init(client: StreamClient, layout: ConnectLayout, mac: SavedMac, pairing: SavedMacPairing, macName: String,
         close: @escaping () -> Void, editing: Binding<Bool>) {
        self.client = client
        self.layout = layout
        self.mac = mac
        self.pairing = pairing
        self.macName = macName
        self.close = close
        _editing = editing
        #if DEBUG
        // The harness's photos of this card: a problem line, or the added line, without typing.
        if UserDefaults.standard.bool(forKey: "SillAddressAdded") {
            _added = State(initialValue: "192.168.1.35")
        } else if let raw = UserDefaults.standard.string(forKey: "SillAddressProblem") {
            switch raw {
            case "address": _problem = State(initialValue: .address)
            case "zone": _problem = State(initialValue: .zone)
            case "notkeepable": _problem = State(initialValue: .notKeepable)
            case "notlocal": _problem = State(initialValue: .notLocal)
            case "full": _problem = State(initialValue: .full(macName))
            case "ineligible": _problem = State(initialValue: .ineligible(macName))
            case "pendingpairing": _problem = State(initialValue: .pendingPairing)
            case "missing": _problem = State(initialValue: .missing(macName))
            default: _problem = State(initialValue: .alreadyDialed(macName))
            }
        }
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
            words
            if let added {
                // "Its": the Mac named just before; its own eligible local addresses come first.
                Label("Added \(added) to \(macName). It’s tried after its own local addresses.",
                      systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(WorkspacePalette.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                fields
            }
            typedList
            Button(action: close) {
                Text(added == nil ? "Cancel" : "Done")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WorkspacePalette.action)
                    .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .onChange(of: focus) { _, f in editing = f != nil }
        .accessibilityAction(.escape, close)
        .background(EscapeKey(action: close))
    }

    // MARK: Words

    @ViewBuilder private var words: some View {
        if editing && (layout.compactPortrait || layout.short) {
            Text("Type a local address for \(macName).")
                .font(.footnote)
                .foregroundStyle(WorkspacePalette.supporting)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Reach \(macName) on this local network when discovery misses it.")
                .font(.footnote)
                .foregroundStyle(WorkspacePalette.supporting)
                .fixedSize(horizontal: false, vertical: true)
            Text("Enter a private IP address or .local name, like 192.168.1.20 or mac-mini.local. No code needed: AppShare still checks it’s \(macName).")
                .font(.footnote)
                .foregroundStyle(WorkspacePalette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: The field

    private var fields: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
            PairingField(prompt: "192.168.1.20 or mac-mini.local", label: "Local address", text: $address,
                         keyboard: .URL, submit: .go, focusFromPadding: { focus = .address })
                .focused($focus, equals: .address)
                .onSubmit(add)
            if let problem { ProblemLine(text: problem.text) }
            Button(action: add) {
                Text("Add")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WorkspacePalette.onAction)
                    .frame(minWidth: 2 * AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                    .padding(.horizontal, AppShareDesign.Space.md)
                    .background(WorkspacePalette.action, in: .rect(cornerRadius: AppShareDesign.Layout.controlRadius))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func add() {
        focus = nil
        if let problem = client.addTypedAddress(address, for: pairing, fallbackName: macName) {
            self.problem = problem
        } else {
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            added = trimmed.isEmpty ? address : trimmed
            problem = nil
            // The line above is a Label, which VoiceOver does not speak by itself.
            AccessibilityNotification.Announcement("Added to \(macName).").post()
        }
    }

    @ViewBuilder private var typedList: some View {
        if let typed = mac.typedAddresses, !typed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Addresses you added")
                    .font(.footnote)
                    .foregroundStyle(WorkspacePalette.supporting)
                    .accessibilityAddTraits(.isHeader)
                ForEach(typed, id: \.self) { savedAddress in
                    let destination = destinationText(savedAddress)
                    let displayedPort = savedAddress.port ?? mac.remotePort
                    HStack(spacing: AppShareDesign.Space.sm) {
                        Text(destination)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(WorkspacePalette.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(role: .destructive) {
                            guard client.removeTypedAddress(savedAddress, displayedPort: displayedPort, for: pairing) else { return }
                            if added != nil {
                                added = nil
                                address = ""
                            }
                            AccessibilityNotification.Announcement("Removed \(destination).").post()
                        } label: {
                            Text("Remove")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(WorkspacePalette.action)
                                .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("Remove \(destination)")
                    }
                }
            }
        }
    }

    private func destinationText(_ address: MacAddress) -> String {
        guard let port = address.port else { return address.host }
        let host = address.host.contains(":") ? "[\(address.host)]" : address.host
        return "\(host):\(port)"
    }
}
