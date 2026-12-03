/// The notification identifies the affected element even if live AX messaging fails.
enum ScopedFieldFocusNotification<Element: Equatable> {
    case editor(Element)
    case window(Element)

    enum Sample {
        case element(Element)
        case messagingFailed
        case unavailable
    }

    func preservesEpoch(
        field: Element, window: Element,
        focusedWindow: () -> Sample, focusedElement: () -> Sample,
        belongsToEditor: (Element) -> Bool
    ) -> Bool {
        let exactEditor: Bool
        switch self {
        case .editor(let element):
            // A different destination can arrive after focus has already returned.
            exactEditor = element == field
            guard exactEditor || belongsToEditor(element) else { return false }
        case .window(let element):
            guard element == window else { return false }
            exactEditor = false
        }

        var windowSample = focusedWindow()
        if case .messagingFailed = windowSample, exactEditor {
            windowSample = focusedWindow()
        }
        guard case .element(let currentWindow) = windowSample, currentWindow == window else { return false }
        switch focusedElement() {
        case .element(let current): return belongsToEditor(current)
        case .messagingFailed: return exactEditor && belongsToEditor(field)
        case .unavailable: return false
        }
    }
}
