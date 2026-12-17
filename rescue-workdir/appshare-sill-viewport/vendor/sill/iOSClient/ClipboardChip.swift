import SwiftUI
import StreamProtocol
import UniformTypeIdentifiers

/// The clipboard's chip over the stream (docs/clipboard-plan.md): "Paste on ‹Mac›", where the text goes
/// with Paste on ‹Mac› Right Away on ("Where the cursor is.": the Paste presses ⌘V there too),
/// else "Then press ⌘V there.", with the system's Paste button and Dismiss; for a moment after a Paste,
/// its note in the same place. Offered by StreamClient (`clipboardChip`, ClipboardPolicy.offersChip);
/// placed and hidden by StreamScreen. Takes no touch outside itself.
///
/// C14: the chip is `bg.surface`, `radius.full`, a `border.primary` hairline and no shadow (depth comes
/// from the surface step on OLED); the note after a Paste is a success or warning banner with its words.
struct ClipboardChip: View {
    @ObservedObject var client: StreamClient
    /// Paste on ‹Mac› Right Away (StreamClient.pasteRightAwayOn), for the words.
    @AppStorage(StreamClient.pasteRightAwayKey) private var pasteRightAway = true
    /// Include Images (StreamClient.clipboardImagesOn), for the words.
    @AppStorage(StreamClient.clipboardImagesKey) private var imagesOn = false

    @ScaledMetric(relativeTo: .subheadline) private var glyph = AppShareDesign.Component.Icon.md

    private var mac: String { client.macName.isEmpty ? "the Mac" : client.macName }

    var body: some View {
        ZStack(alignment: .trailing) {
            if let note = client.clipboardNote {
                noteView(note)
                    .transition(.opacity)
            } else if client.clipboardChip {
                chip
                    .transition(.opacity)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .animation(.easeOut(duration: AppShareDesign.Motion.base), value: client.clipboardChip)
        .animation(.easeOut(duration: AppShareDesign.Motion.base), value: client.clipboardNote)
    }

    private var chip: some View {
        let target = CGFloat(AppShareDesign.MinTarget.ios)
        return HStack(spacing: AppShareDesign.Space.sm) {
            Image(systemName: "doc.on.clipboard")
                .symbolRenderingMode(.monochrome)
                .resizable()
                .scaledToFit()
                .frame(width: glyph, height: glyph)
                .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(ClipboardPolicy.Copy.chipTitle(mac: mac))
                    .font(.appShare(.callout).weight(.semibold))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textPrimary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ClipboardPolicy.Copy.chipSubtitle(rightAway: !client.hostScopedWindow && pasteRightAway))
                    .font(.appShare(.caption))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                    .lineLimit(1)
            }
            .layoutPriority(-1)
            // One element for the words; the Paste button and Dismiss are their own.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ClipboardPolicy.Copy.chipSpoken(mac: mac, device: StreamClient.deviceWord, rightAway: !client.hostScopedWindow && pasteRightAway,
                                                                images: ClipboardPolicy.deviceOffersImages(imagesOn: imagesOn, hostClipboard: client.hostClipboard)))
            .accessibilityAddTraits(.isStaticText)
            ClipboardPasteButton(client: client)
            Button(action: { client.dismissClipboardChip() }) {
                Image(systemName: "xmark")
                    .symbolRenderingMode(.monochrome)
                    .font(.appShare(.footnote).weight(.semibold))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                    .frame(width: target, height: target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ClipboardPolicy.Copy.dismiss)
        }
        .padding(.leading, AppShareDesign.Space.md)
        .padding(.trailing, AppShareDesign.Space.xs)
        .frame(minHeight: AppShareDesign.Component.Chip.height)
        .background(Capsule(style: .continuous).fill(Color(hex: ViewerTheme.palette.bgSurface)))
        .overlay(Capsule(style: .continuous).strokeBorder(Color(hex: ViewerTheme.palette.borderPrimary),
                                                          lineWidth: AppShareDesign.Layout.hairline))
        .accessibilityElement(children: .contain)
    }

    private func noteView(_ note: ClipboardNote) -> some View {
        AppShareBanner(note.warning ? .warning : .success, message: note.text)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(note.spoken)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// The clipboard's card over the stream while Share Clipboard is off: the switch (it starts off, as
/// the One session's card does) and what off means. Turning it on subscribes at once and the chip
/// takes over; it never shows the clipboard's text. C8: `bg.surface`, `radius.lg`, a
/// `border.primary` hairline, no shadow.
struct ClipboardCard: View {
    @ObservedObject var client: StreamClient
    @AppStorage(StreamClient.clipboardKey) private var sharing = false

    @ScaledMetric(relativeTo: .subheadline) private var glyph = AppShareDesign.Component.Icon.md

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppShareDesign.Radius.lg, style: .continuous)
        HStack(alignment: .top, spacing: AppShareDesign.Space.md) {
            Image(systemName: "doc.on.clipboard")
                .symbolRenderingMode(.monochrome)
                .resizable()
                .scaledToFit()
                .frame(width: glyph, height: glyph)
                .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                Text("Clipboard")
                    .font(.appShare(.caption))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                Text(sharing ? "Share clipboard on" : "Share clipboard off")
                    .font(.appShare(.callout).weight(.semibold))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textPrimary))
                Text(sharing ? "Text you copy on your Mac can come here, and text here can go to your Mac."
                             : "Text stays on this device while this is off.")
                    .font(.appShare(.caption))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AppShareSwitch(isOn: $sharing, label: "Share clipboard")
                .onChange(of: sharing) { _, _ in client.clipboardSwitchChanged() }
        }
        .padding(AppShareDesign.Space.md)
        .background(shape.fill(Color(hex: ViewerTheme.palette.bgSurface)))
        .overlay(shape.strokeBorder(Color(hex: ViewerTheme.palette.borderPrimary),
                                   lineWidth: AppShareDesign.Layout.hairline))
        .accessibilityElement(children: .contain)
    }
}

/// A switch drawn from the tokens (no system `Toggle`): a capsule track, `fg.brand` when on and
/// `bg.control` with a `border.primary` hairline when off, and a `fg.primary` thumb that slides.
/// It keeps the switch's meaning for VoiceOver: the toggle trait and an On/Off value.
private struct AppShareSwitch: View {
    @Binding var isOn: Bool
    let label: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let height = AppShareDesign.MinTarget.ios - AppShareDesign.Space.md
        let width = AppShareDesign.MinTarget.ios + AppShareDesign.Space.sm
        let inset = AppShareDesign.Space.xs
        let thumb = height - inset * 2
        Button {
            isOn.toggle()
        } label: {
            Capsule(style: .continuous)
                .fill(Color(hex: isOn ? ViewerTheme.palette.fgBrand : ViewerTheme.palette.bgControl))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color(hex: isOn ? ViewerTheme.palette.fgBrand : ViewerTheme.palette.borderPrimary),
                                      lineWidth: AppShareDesign.Layout.hairline)
                }
                .overlay(alignment: .leading) {
                    Circle()
                        .fill(Color(hex: ViewerTheme.palette.textPrimary))
                        .frame(width: thumb, height: thumb)
                        .padding(inset)
                        .offset(x: isOn ? width - height : 0)
                }
                .frame(width: width, height: height)
                .padding(.vertical, (AppShareDesign.MinTarget.ios - height) / 2)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .easeOut(duration: AppShareDesign.Motion.fast), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isToggle)
    }
}

/// The system's Paste button (SwiftUI's PasteButton, UIPasteControl): the person's tap reads this
/// device's clipboard without iOS asking, and what it read goes to the Mac (`sendClipboard`), pasted
/// there once the Mac has it while Paste on ‹Mac› Right Away is on. Disabled by the system while the
/// clipboard has none of what it takes: text, and an image too while this device offers images
/// (ClipboardPolicy.deviceOffersImages: Include Images on, a Mac that takes them). Its label is the
/// system's ("Paste").
struct ClipboardPasteButton: View {
    @ObservedObject var client: StreamClient
    @AppStorage(StreamClient.pasteRightAwayKey) private var pasteRightAway = true
    @AppStorage(StreamClient.clipboardImagesKey) private var imagesOn = false

    var body: some View {
        let session = client.connectedAt
        let source = client.active
        let scoped = client.hostScopedWindow
        let images = ClipboardPolicy.deviceOffersImages(imagesOn: imagesOn, hostClipboard: client.hostClipboard)
        // The session's route as the button was drawn (read here, on the main thread; the Mac's settings
        // state, which says it, redraws it): an image away from home is fitted to 2 MB.
        let away = client.clipboardAway
        PasteButton(supportedContentTypes: images ? [.plainText, .image] : [.plainText]) { providers in
            Self.read(providers, images: images, cap: ClipboardPolicy.imageCap(away: away)) { strings, image in
                // On the main thread whatever queue the system hands it on. Do not deliver the system paste
                // result after a scoped target or session changed.
                DispatchQueue.main.async {
                    if scoped || client.hostScopedWindow {
                        guard client.connectedAt == session, client.active == source,
                              UIApplication.shared.applicationState == .active else { return }
                    }
                    if let strings { client.sendClipboard(strings) } else { client.sendClipboardImage(image, away: away) }
                }
            }
        }
        .buttonBorderShape(.capsule)
        .labelStyle(.titleAndIcon)
        .tint(Palette.accent)
        .accessibilityHint(ClipboardPolicy.Copy.pasteHint(mac: client.macName.isEmpty ? "the Mac" : client.macName,
                                                          device: StreamClient.deviceWord, rightAway: !client.hostScopedWindow && pasteRightAway,
                                                          images: images))
    }

    /// What the Paste control gave: its text when any item has some (as before), else its first image,
    /// fitted to `cap` off the main thread, upright (ClipboardImage.fitted; nil: it could not be read).
    private static func read(_ providers: [NSItemProvider], images: Bool, cap: Int, done: @escaping @Sendable ([String]?, Data?) -> Void) {
        let texts = providers.filter { $0.canLoadObject(ofClass: String.self) }
        if !texts.isEmpty || !images {
            let group = DispatchGroup(), lock = NSLock()
            var strings = [String?](repeating: nil, count: texts.count)
            for (i, p) in texts.enumerated() {
                group.enter()
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    lock.lock(); strings[i] = s; lock.unlock()
                    group.leave()
                }
            }
            group.notify(queue: .global()) { done(strings.compactMap { $0 }, nil) }
            return
        }
        guard let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }),
              let type = p.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else {
            done([], nil)
            return
        }
        _ = p.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            done(nil, data.flatMap { ClipboardImage.fitted($0, max: cap) })
        }
    }
}
