import SwiftUI
import StreamProtocol

@main
struct SillApp: App {
    /// Only `buildMenu(with:)`: the Mac's menus in the iPad's menu bar on iPadOS 26 (SillAppDelegate).
    @UIApplicationDelegateAdaptor(SillAppDelegate.self) var appDelegate

    init() {
        DispatchQueue.global(qos: .utility).async { _ = AppleFileSender.sweepAbandonedDrops }
    }

    var body: some Scene {
        WindowGroup {
            // iOS 27.1 on the iPhone Duo: the hinge for the layouts (DuoPostureReader); nothing
            // before iOS 27.1 or on a device without a hinge.
            ViewerAppearanceRoot()
        }
    }
}

private struct ViewerAppearanceRoot: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ContentView()
            .readsDuoPosture()
            .preferredColorScheme(ViewerTheme.shared.preferredColorScheme)
            .onChange(of: colorScheme, initial: true) { _, scheme in
                ViewerTheme.shared.systemIsDark = scheme == .dark
            }
    }
}

struct ViewerAppearancePicker: View {
    private var theme: ViewerTheme { .shared }

    var body: some View {
        Menu {
            ForEach(AppShareDesign.Appearance.allCases, id: \.self) { option in
                Button {
                    theme.selection = option
                } label: {
                    if theme.selection == option {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            row("Appearance", value: theme.selection.label)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
    }

    private func row(_ title: String, value: String? = nil) -> some View {
        HStack(spacing: AppShareDesign.Space.sm) {
            Text(title).foregroundStyle(WorkspacePalette.text)
            Spacer(minLength: AppShareDesign.Space.sm)
            if let value { Text(value).foregroundStyle(WorkspacePalette.supporting) }
        }
        .font(.appShare(.callout))
        .frame(minHeight: AppShareDesign.MinTarget.ios)
        .padding(.horizontal, AppShareDesign.Space.md)
        .background(WorkspacePalette.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Radius.md))
        .contentShape(Rectangle())
    }
}

private extension AppShareDesign.Appearance {
    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        case .custom: "Lagoon"
        }
    }
}
