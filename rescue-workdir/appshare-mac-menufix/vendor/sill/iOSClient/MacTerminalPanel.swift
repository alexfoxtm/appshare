import Network
import SafariServices
import StreamProtocol
import SwiftTerm
import SwiftUI
import UIKit

/// One terminal and its scrollback, owned by a single stream connection. Used on the main thread.
final class MacTerminalPanelSession: NSObject, ObservableObject, TerminalViewDelegate {
    let id = UUID()
    let owner: NWConnection
    let resumable: Bool
    let persistence: Persistence?
    struct Persistence {
        let pairing: MacTerminalSessionStore.Pairing
        let session: UUID
        let reattaching: Bool
        let scene: String?
    }
    @Published private(set) var ready = false
    @Published private(set) var inputSuspended = false
    private let restoring: Bool
    private var outputFilter = MacTerminal.OutputFilter()
    let view = AppShareTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
    private var grid: Grid?
    private var sentGrid: Grid?
    private var deadline: DispatchWorkItem?
    private var replayBytes = 0
    private weak var client: StreamClient?

    private struct Grid: Equatable {
        let columns: Int
        let rows: Int
    }

    init(owner: NWConnection, client: StreamClient, resumable: Bool, persistence: Persistence?, restoring: Bool) {
        self.owner = owner
        self.resumable = resumable
        self.persistence = persistence
        self.restoring = restoring
        self.client = client
        super.init()
        view.terminalDelegate = self
        view.nativeForegroundColor = UIColor(Palette.text)
        view.nativeBackgroundColor = .black
        view.caretColor = UIColor(Palette.accent)
        view.keyboardAppearance = .dark
        view.contentInsetAdjustmentBehavior = .never
        view.accessibilityLabel = "Mac Terminal"
        view.setExtendedKeys(true)
        view.onLayout = { [weak self] in self?.updateGrid() }
        view.onPasteTooLarge = { [weak self] in
            self?.client?.macTerminalNotice = "Paste up to 16 KB at a time in Terminal."
        }
    }

    private func send(_ command: MacTerminal.Command) -> Bool {
        client?.sendMacTerminal(command, for: self) == true
    }

    private func updateGrid() {
        guard view.window != nil, view.bounds.width > 0, view.bounds.height > 0,
              let client, client.macTerminal === self else { return }
        let terminal = view.getTerminal()
        guard terminal.cols >= 2, terminal.rows >= 2 else { return }
        let next = Grid(columns: min(terminal.cols, 360), rows: min(terminal.rows, 120))
        grid = next
        if sentGrid == nil {
            let command: MacTerminal.Command
            if let persistence {
                command = persistence.reattaching
                    ? .reattach(session: persistence.session, columns: next.columns, rows: next.rows)
                    : .start(session: persistence.session, columns: next.columns, rows: next.rows)
            } else {
                command = .open(columns: next.columns, rows: next.rows)
            }
            guard send(command) else {
                client.closeMacTerminal(notice: "Couldn’t open Terminal.")
                return
            }
            sentGrid = next
            armOpenDeadline()
        } else {
            sendResize()
        }
    }

    private func armOpenDeadline() {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let client = self.client, client.macTerminal === self, !self.ready else { return }
            client.closeMacTerminal(notice: "The Mac didn’t respond to Terminal.")
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func sendResize() {
        guard ready, let grid, grid != sentGrid else { return }
        if send(.resize(columns: grid.columns, rows: grid.rows)) { sentGrid = grid }
    }

    func receive(_ command: MacTerminal.Command) {
        guard sentGrid != nil else { return }
        switch command {
        case .opened where !ready:
            deadline?.cancel()
            deadline = nil
            ready = true
            view.keyboardReady = !inputSuspended
            sendResize()
            if !inputSuspended && !restoring { _ = view.becomeFirstResponder() }
        case .output(let bytes) where ready || resumable:
            if !ready {
                guard replayBytes <= 2 * 1024 * 1024 - bytes.count else {
                    client?.closeMacTerminal(notice: "Terminal history could not be restored.")
                    return
                }
                replayBytes += bytes.count
                armOpenDeadline()
            }
            // History arrives before opened. Terminal response callbacks cannot send input until ready.
            let text = outputFilter.filter(bytes)
            if !text.isEmpty {
                view.appendOutput(text)
            }
        case .ended(let reason):
            let notice: String?
            switch reason {
            case .exited:
                client?.forgetEndedMacTerminal(self)
                notice = "Terminal session ended."
            case .missing:
                guard persistence?.reattaching == true, !ready else { return }
                client?.missingMacTerminal(self)
                return
            case .unavailable: notice = "Terminal is unavailable on this Mac."
            case .busy: notice = "The Mac already has a Terminal session."
            case .failed: notice = "Terminal stopped unexpectedly."
            case .locked, .disconnected, .paused: notice = nil
            }
            client?.closeMacTerminal(notice: notice, sendClose: false)
        default:
            break
        }
    }

    func suspendInput(_ suspend: Bool) {
        guard inputSuspended != suspend else { return }
        inputSuspended = suspend
        view.keyboardReady = ready && !suspend
        if suspend { _ = view.resignFirstResponder() }
    }

    func endTerminal() { client?.endMacTerminal() }

    func close(command: MacTerminal.Command?) {
        if let command, sentGrid != nil { _ = send(command) }
        deadline?.cancel()
        deadline = nil
        client = nil
        view.terminalDelegate = nil
        view.onLayout = nil
        view.onPasteTooLarge = nil
        view.keyboardReady = false
        _ = view.resignFirstResponder()
        view.isHidden = true
        // SwiftTerm's display link retains the view until explicitly invalidated.
        view.updateUiClosed()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard ready, !inputSuspended, source === view, view.acceptsTerminalInput else { return }
        guard data.count <= AppShareTerminalView.maxPasteBytes else { return }
        view.endSelectionForInput()
        var remaining = data
        while !remaining.isEmpty {
            let chunk = remaining.prefix(MacTerminal.maxChunkBytes)
            guard send(.input(Data(chunk))) else {
                client?.closeMacTerminal(notice: "Terminal lost its connection.")
                return
            }
            remaining = remaining.dropFirst(chunk.count)
        }
    }

    // Native bounds drive the grid. Escape sequences cannot resize the viewer.
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

final class AppShareTerminalView: TerminalView, UIEditMenuInteractionDelegate {
    static let maxPasteBytes = 4 * MacTerminal.maxChunkBytes
    var onLayout: (() -> Void)?
    var onPasteTooLarge: (() -> Void)?
    var keyboardReady = false {
        didSet {
            if !keyboardReady {
                textActionGeneration = UUID()
                textActionController?.dismiss(animated: false)
                textActionController = nil
                lastTouchedLine = nil
                dismissSelection()
                pendingSelectionOutput.removeAll(keepingCapacity: false)
            }
        }
    }
    private var textActionGeneration = UUID()
    private weak var textActionController: UIViewController?
    private var linkTapInstalled = false
    private var lastTouchedLine: String?
    private var selectionPoint = CGPoint.zero
    private var pendingSelectionOutput: [UInt8] = []
    private lazy var selectionMenu = UIEditMenuInteraction(delegate: self)
    private var selectionMenusInstalled = false
    private let observedSelectionGestures = NSHashTable<UIGestureRecognizer>.weakObjects()
    override var contentOffset: CGPoint {
        didSet { if contentOffset != oldValue { lastTouchedLine = nil } }
    }
    private var swiftTermKeyRow: UIView?
    private var prefersExtendedKeys = true
    private lazy var extendedKeyRow = MacTerminalKeyRow(terminal: self)
    private var reportedSize: CGSize?
    private var reportScheduled = false
    /// The SwiftUI division update invalidates the separately hosted accessory's layout.
    var bookFold: CGRect? {
        didSet {
            if bookFold != oldValue {
                extendedKeyRow.setNeedsLayout()
                updateKeyRow()
            }
        }
    }
    var simulatedBookFold: CGRect? { didSet { extendedKeyRow.setNeedsLayout() } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, !linkTapInstalled { installLinkTap() }
        if window != nil, !selectionMenusInstalled { installSelectionMenus() }
        if window == nil { dismissSelection() }
        reportedSize = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.size != reportedSize, !reportScheduled else { return }
        dismissSelection()
        reportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reportScheduled = false
            guard self.window != nil else { return }
            self.reportedSize = self.bounds.size
            self.onLayout?()
        }
    }

    override func paste(_ sender: Any?) {
        guard canUseTextActions, let text = UIPasteboard.general.string else { return }
        endSelectionForInput()
        requestPaste(text)
    }

    private var canUseTextActions: Bool {
        keyboardReady && !isHidden && window?.windowScene?.activationState == .foregroundActive
    }

    var acceptsTerminalInput: Bool {
        canUseTextActions && textActionController?.presentingViewController == nil
    }

    private func requestPaste(_ text: String) {
        let bracketed = getTerminal().bracketedPasteMode
        let markerBytes = bracketed ? 12 : 0
        guard text.utf8.count + markerBytes <= Self.maxPasteBytes else {
            onPasteTooLarge?()
            return
        }
        if !bracketed, text.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) {
            let alert = UIAlertController(title: "Paste Multiple Lines?",
                                          message: "This terminal may run each line as a command when pasted.",
                                          preferredStyle: .alert)
            let generation = textActionGeneration
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Paste", style: .default) { [weak self, weak alert] _ in
                guard let self, self.textActionGeneration == generation, self.canUseTextActions else { return }
                self.afterTextActionDismissal(alert) { [weak self] in self?.sendPaste(text) }
            })
            presentTextAction(alert)
        } else {
            sendPaste(text)
        }
    }

    private func sendPaste(_ text: String) {
        guard canUseTextActions else { return }
        let bracketed = getTerminal().bracketedPasteMode
        guard text.utf8.count + (bracketed ? 12 : 0) <= Self.maxPasteBytes else { onPasteTooLarge?(); return }
        // A clipboard can contain a bracketed-paste terminator or other terminal controls.
        // Keep ordinary text and line breaks so it cannot escape the paste envelope.
        let plainText = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || $0 == "\t" || $0 == "\n" || $0 == "\r"
        }))
        var bytes = Array(plainText.utf8)
        guard !bytes.isEmpty else { return }
        if bracketed {
            bytes = EscapeSequences.bracketedPasteStart + bytes + EscapeSequences.bracketedPasteEnd
        }
        terminalDelegate?.send(source: self, data: bytes[...])
    }

    func copySelectedText() {
        guard canUseTextActions, selectionActive else { return }
        if let text = getSelection(), !text.isEmpty { UIPasteboard.general.string = text }
        dismissSelection()
    }

    override func copy(_ sender: Any?) { copySelectedText() }

    func selectTerminalText() {
        guard canUseTextActions else { return }
        selectAll(self)
    }

    override func selectAll(_ sender: Any?) {
        guard canUseTextActions else { return }
        selectionPoint = .zero
        super.selectAll(sender)
        showSelectionMenu()
    }

    func copyTouchedLine() {
        guard canUseTextActions else { return }
        defer { endSelectionForInput() }
        let cursorRow = max(0, lineCount - getTerminal().rows + getTerminal().buffer.y)
        let row = selectionActive && selectionPoint != .zero && cellHeight > 0
            ? Int(selectionPoint.y / cellHeight) : cursorRow
        if let text = lastTouchedLine ?? lineText(row), !text.isEmpty { UIPasteboard.general.string = text }
    }

    func appendOutput(_ bytes: [UInt8]) {
        guard keyboardReady else {
            lastTouchedLine = nil
            feed(byteArray: bytes[...])
            return
        }
        // Keep the selected cells stable while the shell continues producing output. A busy
        // process cannot retain unlimited output in a paused selection.
        if selectionActive, pendingSelectionOutput.count + bytes.count <= 1 << 20 {
            pendingSelectionOutput.append(contentsOf: bytes)
            return
        }
        if selectionActive { dismissSelection() }
        flushSelectionOutput()
        lastTouchedLine = nil
        feed(byteArray: bytes[...])
    }

    private func flushSelectionOutput() {
        guard !selectionActive, !pendingSelectionOutput.isEmpty else { return }
        let bytes = pendingSelectionOutput
        pendingSelectionOutput.removeAll(keepingCapacity: false)
        lastTouchedLine = nil
        feed(byteArray: bytes[...])
    }

    func endSelectionForInput() {
        if selectionActive { dismissSelection() } else { flushSelectionOutput() }
    }

    private func dismissSelection() {
        selectionPoint = .zero
        selectionMenu.dismissMenu()
        UIMenuController.shared.hideMenu()
        selectNone()
        flushSelectionOutput()
    }

    private func installSelectionMenus() {
        selectionMenusInstalled = true
        addInteraction(selectionMenu)
        observeSelectionGestures()
    }

    private func observeSelectionGestures() {
        for recognizer in gestureRecognizers ?? [] {
            let selectionGesture = recognizer is UILongPressGestureRecognizer ||
                (recognizer as? UITapGestureRecognizer).map { $0.numberOfTapsRequired > 1 } == true ||
                (selectionActive && recognizer is UIPanGestureRecognizer && recognizer !== panGestureRecognizer)
            guard selectionGesture, !observedSelectionGestures.contains(recognizer) else { continue }
            observedSelectionGestures.add(recognizer)
            recognizer.addTarget(self, action: #selector(selectionGestureChanged(_:)))
        }
    }

    @objc private func selectionGestureChanged(_ recognizer: UIGestureRecognizer) {
        guard canUseTextActions else { return }
        if recognizer is UIPanGestureRecognizer, recognizer.state == .began || recognizer.state == .changed {
            selectionMenu.dismissMenu()
            return
        }
        let isLongPress = recognizer is UILongPressGestureRecognizer
        let startsWord = isLongPress && recognizer.state == .began
        guard startsWord || (!isLongPress && recognizer.state == .ended) else { return }
        selectionPoint = recognizer.location(in: self)
        let generation = textActionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.canUseTextActions, self.textActionGeneration == generation else { return }
            // The pinned SwiftTerm long-press handler records this word for its native Select
            // action. Reuse it, including its Unicode selection and draggable handles.
            if startsWord { self.select(nil) }
            self.observeSelectionGestures()
            self.showSelectionMenu()
        }
    }

    override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.selectionActive {
                self.selectionPoint = .zero
                self.selectionMenu.dismissMenu()
                self.flushSelectionOutput()
            } else {
                self.observeSelectionGestures()
            }
        }
    }

    private func showSelectionMenu() {
        let generation = textActionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.canUseTextActions, self.selectionActive,
                  self.textActionGeneration == generation else { return }
            UIMenuController.shared.hideMenu()
            let anchor = self.selectionPoint
            let point = anchor != .zero && self.bounds.contains(anchor) ? anchor
                : CGPoint(x: self.bounds.midX, y: self.bounds.midY)
            self.selectionMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard canUseTextActions, selectionActive else { return nil }
        let generation = textActionGeneration
        func action(_ title: String, _ perform: @escaping (AppShareTerminalView) -> Void) -> UIAction {
            UIAction(title: title) { [weak self] _ in
                guard let self, self.canUseTextActions, self.textActionGeneration == generation else { return }
                perform(self)
            }
        }
        return UIMenu(children: [
            action("Copy") { $0.copySelectedText() },
            action("Copy Line") { $0.copyTouchedLine() },
            action("Select All") { $0.selectTerminalText() },
            action("Paste") { $0.paste(nil) },
            action("Cancel Selection") { $0.dismissSelection() }
        ])
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first {
            let height = cellHeight
            if height > 0 {
                let line = lineText(Int(touch.location(in: self).y / height))
                lastTouchedLine = line?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? line : nil
            }
        }
        super.touchesBegan(touches, with: event)
    }

    private var cellHeight: CGFloat { getOptimalFrameSize().height / CGFloat(max(1, getTerminal().rows)) }
    private var lineCount: Int {
        guard cellHeight > 0 else { return 0 }
        return max(0, Int((contentSize.height / cellHeight).rounded()))
    }

    private func lineText(_ row: Int) -> String? {
        guard row >= 0, row < lineCount else { return nil }
        return getTerminal().getText(start: Position(col: 0, row: row),
                                     end: Position(col: getTerminal().cols, row: row))
    }

    private lazy var urlDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private func explicitWebURL(_ result: NSTextCheckingResult, in text: String) -> URL? {
        guard let range = Range(result.range, in: text) else { return nil }
        let visible = String(text[range])
        guard visible.utf8.count <= 2048,
              visible.lowercased().hasPrefix("https://") || visible.lowercased().hasPrefix("http://"),
              !visible.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: visible), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
    private func webLink(at point: CGPoint) -> URL? {
        guard canUseTextActions, !selectionActive,
              !(allowMouseReporting && getTerminal().mouseMode != .off),
              cellHeight > 0 else { return nil }
        let terminal = getTerminal()
        let cellWidth = getOptimalFrameSize().width / CGFloat(max(1, terminal.cols))
        guard cellWidth > 0 else { return nil }
        let row = Int(point.y / cellHeight)
        let column = Int(point.x / cellWidth)
        guard row >= 0, row < lineCount, column >= 0, column < terminal.cols else { return nil }
        let first = max(0, row - 4)
        let last = min(lineCount - 1, row + 4)
        let text = terminal.getText(start: Position(col: 0, row: first), end: Position(col: terminal.cols, row: last))
        let prefix = terminal.getText(start: Position(col: 0, row: first), end: Position(col: column, row: row))
        let offset = prefix.utf16.count
        guard let result = urlDetector?.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .first(where: { NSLocationInRange(offset, $0.range) }) else { return nil }
        return explicitWebURL(result, in: text)
    }

    func chooseVisibleLink() {
        guard canUseTextActions else { return }
        endSelectionForInput()
        guard cellHeight > 0, lineCount > 0 else { return }
        let first = max(0, min(lineCount - 1, Int(contentOffset.y / cellHeight)))
        let last = min(lineCount - 1, Int((contentOffset.y + bounds.height) / cellHeight))
        let terminal = getTerminal()
        let text = terminal.getText(start: Position(col: 0, row: first), end: Position(col: terminal.cols, row: last))
        var links: [URL] = []
        for match in urlDetector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            if let url = explicitWebURL(match, in: text), !links.contains(url) { links.append(url) }
            if links.count == 20 { break }
        }
        let sheet = UIAlertController(title: "Terminal Links", message: links.isEmpty ? "No web links are visible in Terminal." : nil,
                                         preferredStyle: .actionSheet)
        let generation = textActionGeneration
        for url in links {
            sheet.addAction(UIAlertAction(title: url.absoluteString, style: .default) { [weak self, weak sheet] _ in
                guard let self, self.textActionGeneration == generation else { return }
                self.afterTextActionDismissal(sheet) { [weak self] in
                    self?.showLinkActions(url, at: nil)
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        presentTextAction(sheet)
    }

    private func installLinkTap() {
        linkTapInstalled = true
        let tap = TerminalLinkTap(target: self, action: #selector(openTappedLink(_:)))
        tap.shouldRecognize = { [weak self] point in self?.webLink(at: point) != nil }
        for recognizer in gestureRecognizers ?? [] {
            if let existing = recognizer as? UITapGestureRecognizer {
                if existing.numberOfTapsRequired > 1 { tap.require(toFail: existing) }
                else { existing.require(toFail: tap) }
            }
        }
        addGestureRecognizer(tap)
    }

    @objc private func openTappedLink(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let url = webLink(at: recognizer.location(in: self)) else { return }
        showLinkActions(url, at: recognizer.location(in: self))
    }

    private func showLinkActions(_ url: URL, at point: CGPoint?) {
        let generation = textActionGeneration
        let alert = UIAlertController(title: "Terminal Link", message: url.absoluteString, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "Open Link", style: .default) { [weak self, weak alert] _ in
            guard let self, self.textActionGeneration == generation else { return }
            self.afterTextActionDismissal(alert) { [weak self] in
                self?.presentTextAction(SFSafariViewController(url: url))
            }
        })
        alert.addAction(UIAlertAction(title: "Copy Link", style: .default) { [weak self] _ in
            guard let self, self.textActionGeneration == generation, self.canUseTextActions else { return }
            UIPasteboard.general.url = url
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        presentTextAction(alert, at: point)
    }

    private func afterTextActionDismissal(_ controller: UIViewController?, perform: @escaping () -> Void) {
        let generation = textActionGeneration
        // UIKit may invoke the action before or after its automatic dismissal finishes.
        Task { @MainActor [weak self, weak controller] in
            for _ in 0..<40 {
                guard let self, self.canUseTextActions, self.textActionGeneration == generation else { return }
                if controller?.presentingViewController == nil, controller?.isBeingDismissed != true {
                    perform()
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private func presentTextAction(_ controller: UIViewController, at point: CGPoint? = nil) {
        guard canUseTextActions, var presenter = window?.rootViewController else { return }
        while let shown = presenter.presentedViewController, !shown.isBeingDismissed { presenter = shown }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = point.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) }
                ?? CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        }
        textActionController = controller
        _ = resignFirstResponder()
        presenter.present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    override func becomeFirstResponder() -> Bool {
        guard keyboardReady, !isHidden, window?.windowScene?.activationState == .foregroundActive else { return false }
        // SwiftTerm asks for keyboard focus when its long press records the selected cell.
        if !isFirstResponder, (gestureRecognizers ?? []).contains(where: {
            $0 is UILongPressGestureRecognizer && $0.state == .began
        }) { return false }
        return super.becomeFirstResponder()
    }

    func setExtendedKeys(_ enabled: Bool) {
        if swiftTermKeyRow == nil { swiftTermKeyRow = inputAccessoryView }
        prefersExtendedKeys = enabled
        updateKeyRow()
    }

    private func updateKeyRow() {
        let useExtended = prefersExtendedKeys || bookFold != nil
        let accessory = useExtended ? extendedKeyRow : swiftTermKeyRow
        guard inputAccessoryView !== accessory else { return }
        controlModifier = false
        (swiftTermKeyRow as? TerminalAccessory)?.controlModifier = false
        inputView = nil
        inputAccessoryView = accessory
        if isFirstResponder { reloadInputViews() }
    }

    override func resignFirstResponder() -> Bool {
        controlModifier = false
        return super.resignFirstResponder()
    }

    override func windowCommand(source: Terminal, command: Terminal.WindowManipulationCommand) -> [UInt8]? { nil }
}

private final class TerminalLinkTap: UITapGestureRecognizer {
    var shouldRecognize: ((CGPoint) -> Bool)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, let view, shouldRecognize?(touch.location(in: view)) == true else {
            state = .failed
            return
        }
        super.touchesBegan(touches, with: event)
    }
}

/// An input accessory owned by the terminal responder, so UIKit docks it above its keyboard.
private final class MacTerminalKeyRow: UIInputView {
    private static let target = CGFloat(AppShareDesign.MinTarget.ios)
    private static let padding = CGFloat(AppShareDesign.Space.xs)
    private weak var terminal: AppShareTerminalView?
    private var controlKey: UIButton?
    private var rowLeading: NSLayoutConstraint!
    private var hideTrailing: NSLayoutConstraint!

    init(terminal: AppShareTerminalView) {
        self.terminal = terminal
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.target + 2 * Self.padding),
                   inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleWidth
        backgroundColor = UIColor(Palette.bar)
        semanticContentAttribute = .forceLeftToRight
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = true
        addSubview(scroll)

        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.spacing = Self.padding
        scroll.addSubview(row)
        func add(_ label: String, name: String? = nil, _ action: @escaping (AppShareTerminalView) -> Void) {
            row.addArrangedSubview(key(label, name: name, action))
        }

        let control = key("Ctrl", name: "Control next key") { [weak self] view in
            view.controlModifier.toggle()
            self?.showControlState()
        }
        controlKey = control
        row.addArrangedSubview(control)
        add("Esc", name: "Escape") { Self.send(EscapeSequences.cmdEsc, to: $0) }
        add("Tab") { Self.send(EscapeSequences.cmdTab, to: $0) }
        for (label, name, code) in [("↑", "Up arrow", UInt8(0x41)), ("↓", "Down arrow", 0x42),
                                     ("←", "Left arrow", 0x44), ("→", "Right arrow", 0x43)] {
            add(label, name: name) { Self.sendCursorKey(code, to: $0) }
        }
        add("Shift+Tab", name: "Shift Tab") { Self.send(EscapeSequences.cmdBackTab, to: $0) }
        add("Ctrl-C", name: "Control C") { Self.send([0x03], to: $0) }
        for (symbol, name) in Self.shellSymbols {
            add(symbol, name: name) { $0.insertText(symbol) }
        }
        add("Home") { Self.sendCursorKey(0x48, to: $0) }
        add("End") { Self.sendCursorKey(0x46, to: $0) }
        add("PgUp", name: "Page Up") { Self.sendNumberedKey(EscapeSequences.cmdPageUp, to: $0) }
        add("PgDn", name: "Page Down") { Self.sendNumberedKey(EscapeSequences.cmdPageDown, to: $0) }
        for (offset, bytes) in EscapeSequences.cmdF.enumerated() {
            add("F\(offset + 1)") { Self.sendNumberedKey(bytes, to: $0) }
        }
        let mouse = makeButton("Mouse", name: "Terminal mouse reporting")
        mouse.accessibilityValue = terminal.allowMouseReporting ? "On" : "Off"
        mouse.addAction(UIAction { [weak mouse, weak terminal] _ in
            guard let terminal, terminal.keyboardReady, terminal.isFirstResponder else { return }
            terminal.allowMouseReporting.toggle()
            mouse?.accessibilityValue = terminal.allowMouseReporting ? "On" : "Off"
        }, for: .touchUpInside)
        row.addArrangedSubview(mouse)

        let hide = key("", name: "Hide keyboard") { _ = $0.resignFirstResponder() }
        hide.configuration?.image = UIImage(systemName: "keyboard.chevron.compact.down")
        addSubview(hide)
        rowLeading = scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor)
        // Bounds, not the safe-area guide: that guide's trailing inset can be the landscape
        // status strip, which is still on screen, and would leave a blank gap past the key.
        hideTrailing = hide.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.padding)
        NSLayoutConstraint.activate([
            rowLeading,
            scroll.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -Self.padding),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: Self.padding),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -Self.padding),
            row.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Self.padding),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Self.padding),
            row.heightAnchor.constraint(equalToConstant: Self.target),
            hideTrailing,
            hide.centerYAnchor.constraint(equalTo: centerYAnchor),
            hide.heightAnchor.constraint(equalToConstant: Self.target),
        ])
        showControlState()
        NotificationCenter.default.addObserver(self, selector: #selector(controlReset(_:)),
                                               name: .terminalViewControlModifierReset, object: terminal)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.target + 2 * Self.padding)
    }

    override func layoutSubviews() {
        var leading: CGFloat = 0
        // The hide key stays at the accessory's visible trailing edge. Only the part that
        // falls outside the window is inset; a book fold does not open a blank gap beside it.
        let trailing = Self.padding + offWindowTrailing()
        if let terminal, let terminalWindow = terminal.window, let scene = terminalWindow.windowScene, window != nil {
            // UIKit can host the accessory in a separate window. Convert through the scene's
            // screen so the row also works when the system keyboard already fits on one page.
            let screen = scene.screen.coordinateSpace
            let safe = bounds.inset(by: safeAreaInsets)
            let band = (terminal.simulatedBookFold ?? Self.bookDivision(in: terminalWindow)).map {
                convert(terminalWindow.convert($0, to: screen), from: screen)
            }
            if let band, band.intersects(safe) {
                let rightWidth = safe.maxX - band.maxX
                let leftWidth = band.minX - safe.minX
                let minimumWidth = 2 * Self.target + 4 * Self.padding
                let center = CGPoint(x: terminal.bounds.midX, y: terminal.bounds.midY)
                let terminalOnLeft = convert(terminal.convert(center, to: screen), from: screen).x < band.midX
                let keepOnLeadingPage = leftWidth >= minimumWidth && (terminalOnLeft || rightWidth < minimumWidth)
                if !keepOnLeadingPage, rightWidth >= minimumWidth {
                    leading = band.maxX - safe.minX
                }
            }
        }
        if rowLeading.constant != leading { rowLeading.constant = leading }
        if hideTrailing.constant != -trailing { hideTrailing.constant = -trailing }
        super.layoutSubviews()
    }

    /// How far this accessory's trailing edge sits past its window. The safe-area trailing
    /// inset is separate: on the Duo it can be the 84 pt side strip, which is still visible.
    private func offWindowTrailing() -> CGFloat {
        guard let window else { return 0 }
        let inWindow = convert(bounds, to: window)
        let visible = inWindow.intersection(window.bounds)
        guard !visible.isNull, !visible.isEmpty else { return 0 }
        return max(0, bounds.maxX - convert(visible, from: window).maxX)
    }

    private static func bookDivision(in window: UIWindow) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return window.reservedRegions(kind: .division).map(\.frame).first { $0.height > $0.width }
    }

    private func key(_ label: String, name: String?, _ action: @escaping (AppShareTerminalView) -> Void) -> UIButton {
        let button = makeButton(label, name: name)
        button.addAction(UIAction { [weak terminal] _ in
            guard let terminal, terminal.keyboardReady, terminal.isFirstResponder else { return }
            action(terminal)
        }, for: .touchUpInside)
        return button
    }

    /// A key cap's fill and label (C16): `bg.control` with its label in `text.primary`, `bg.controlOpen`
    /// while pressed, and a latched modifier (Ctrl armed for the next key) `bg.brandSubtle` with
    /// `text.brand`.
    static func capColors(pressed: Bool, latched: Bool) -> (fill: UInt32, label: UInt32) {
        if latched { return (AppShareDesign.Bg.brandSubtle, AppShareDesign.Text.brand) }
        return (pressed ? AppShareDesign.Bg.controlOpen : AppShareDesign.Bg.control, AppShareDesign.Text.primary)
    }

    /// The caps' labels: `callout` semibold, scaling with the person's text size up to what the 44 pt
    /// cap holds.
    private static var capFont: UIFont {
        let callout = UIFont.preferredFont(forTextStyle: .subheadline)
        let semibold = callout.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold],
        ])
        return UIFont(descriptor: semibold, size: 0)
    }

    private func makeButton(_ label: String, name: String?) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = name ?? label
        button.maximumContentSizeCategory = .accessibilityMedium
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        var configuration = UIButton.Configuration.plain()
        configuration.title = label
        configuration.titleLineBreakMode = .byClipping
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = Self.capFont
            return outgoing
        }
        let inset = CGFloat(AppShareDesign.Space.sm)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
        // `radius.sm`: these caps stand the full 44 pt target, not the phone row's dense ones.
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = CGFloat(AppShareDesign.Radius.sm)
        button.configuration = configuration
        button.configurationUpdateHandler = { [weak self] button in self?.paintCap(button) }
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.target).isActive = true
        return button
    }

    /// Colours a cap for its state: pressed, or for Ctrl, armed.
    private func paintCap(_ button: UIButton) {
        let latched = button === controlKey && terminal?.controlModifier == true
        let colors = Self.capColors(pressed: button.isHighlighted, latched: latched)
        let label = UIColor(Color(hex: colors.label))
        button.configuration?.background.backgroundColor = UIColor(Color(hex: colors.fill))
        button.configuration?.baseForegroundColor = label
        button.tintColor = label
    }

    @objc private func controlReset(_ notification: Notification) { showControlState() }

    private func showControlState() {
        let armed = terminal?.controlModifier == true
        controlKey?.accessibilityValue = armed ? "On for next key" : "Off"
        controlKey?.setNeedsUpdateConfiguration()
    }

    private static func send(_ bytes: [UInt8], to terminal: AppShareTerminalView) {
        terminal.controlModifier = false
        terminal.send(bytes)
    }

    private static func sendCursorKey(_ final: UInt8, to terminal: AppShareTerminalView) {
        if terminal.controlModifier {
            send([0x1b, 0x5b, 0x31, 0x3b, 0x35, final], to: terminal)
        } else {
            let prefix: UInt8 = terminal.getTerminal().applicationCursor ? 0x4f : 0x5b
            send([0x1b, prefix, final], to: terminal)
        }
    }

    private static func sendNumberedKey(_ bytes: [UInt8], to terminal: AppShareTerminalView) {
        if terminal.controlModifier, let final = bytes.last {
            let prefix = bytes[1] == 0x4f ? [UInt8(0x1b), 0x5b, 0x31] : Array(bytes.dropLast())
            send(prefix + [0x3b, 0x35, final], to: terminal)
        } else {
            send(bytes, to: terminal)
        }
    }

    private static let shellSymbols = [
        ("|", "Pipe"), ("~", "Tilde"), ("/", "Slash"), ("-", "Hyphen"),
        ("`", "Backtick"), ("\\", "Backslash"), ("_", "Underscore"), ("=", "Equals"),
        ("(", "Left parenthesis"), (")", "Right parenthesis"),
        ("[", "Left bracket"), ("]", "Right bracket"), ("{", "Left brace"), ("}", "Right brace"),
        ("'", "Single quote"), ("\"", "Double quote"), ("$", "Dollar sign"), ("&", "Ampersand"),
        ("*", "Asterisk"), ("+", "Plus"), ("<", "Less than"), (">", "Greater than"),
        (";", "Semicolon"), (":", "Colon"), ("@", "At sign"), ("#", "Hash"),
        ("%", "Percent"), ("^", "Caret"), ("!", "Exclamation mark"), ("?", "Question mark"),
        (".", "Period"), (",", "Comma"),
    ]
}

struct MacTerminalPanel: View {
    @ObservedObject var session: MacTerminalPanelSession
    let bookFold: CGRect?
    let simulatedBookFold: CGRect?
    let backLabel: String
    let leadingInset: CGFloat
    let inputBlocked: Bool
    let close: () -> Void
    @State private var endConfirmationPresented = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: CGFloat(AppShareDesign.Space.xs)) {
                    Button(action: close) {
                        Text(session.resumable ? "Hide" : "Close").font(.subheadline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(minWidth: CGFloat(AppShareDesign.MinTarget.ios),
                                   minHeight: CGFloat(AppShareDesign.MinTarget.ios))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel((session.resumable ? "Hide Terminal and return to " : "Close Terminal and return to ") + backLabel)
                    .accessibilityHint(session.resumable ? "The shell keeps running on your Mac." : "Ends this Terminal session.")
                    HStack(spacing: CGFloat(AppShareDesign.Space.xs)) {
                        Text("Terminal").font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityAddTraits(.isHeader)
                        if !session.ready {
                            ProgressView().controlSize(.small).accessibilityLabel(
                                session.persistence?.reattaching == true ? "Restoring Terminal" : "Opening Terminal"
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .layoutPriority(-1)
                    Menu {
                        Button("Copy Selected Text") { session.view.copySelectedText() }
                        Button("Copy Line") { session.view.copyTouchedLine() }
                        Button("Select All Text") { session.view.selectTerminalText() }
                        Button("Paste") { session.view.paste(nil) }
                        Button("Open Link…") { session.view.chooseVisibleLink() }
                        if session.resumable {
                            Divider()
                            Button("End Terminal…", role: .destructive) { endConfirmationPresented = true }
                        }
                    } label: {
                        icon("text.cursor")
                    }
                    .disabled(!session.ready || session.inputSuspended)
                    .accessibilityLabel("Terminal text actions")
                    Menu {
                        Button("AppShare Extended Keys") { session.view.setExtendedKeys(true) }
                        Button("SwiftTerm Keys") { session.view.setExtendedKeys(false) }
                            .disabled(bookFold != nil)
                    } label: {
                        icon("keyboard")
                    } primaryAction: {
                        if session.view.isFirstResponder {
                            _ = session.view.resignFirstResponder()
                        } else {
                            _ = session.view.becomeFirstResponder()
                        }
                    }
                    .disabled(!session.ready || session.inputSuspended)
                    .accessibilityLabel("Toggle Terminal keyboard")
            }
            .padding(.leading, leadingInset)
            .padding(.trailing, CGFloat(AppShareDesign.Layout.gutter))
            .buttonStyle(.borderless)
            .padding(.vertical, CGFloat(AppShareDesign.Space.xs))
            .background(Palette.bar)
            TerminalSurface(view: session.view, bookFold: bookFold, simulatedBookFold: simulatedBookFold)
                .padding(CGFloat(AppShareDesign.Space.sm))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Palette.text)
        .background(.black)
        .clipped()
        .onChange(of: inputBlocked || endConfirmationPresented, initial: true) { _, blocked in
            session.suspendInput(blocked)
        }
        .confirmationDialog("End Terminal?", isPresented: $endConfirmationPresented, titleVisibility: .visible) {
            Button("End Terminal", role: .destructive) { session.endTerminal() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This ends the shell and its running commands on your Mac.")
        }
    }

    private func icon(_ name: String) -> some View {
        let target = CGFloat(AppShareDesign.MinTarget.ios)
        return Image(systemName: name)
            .frame(width: target, height: target)
            .contentShape(Rectangle())
    }

    private struct TerminalSurface: UIViewRepresentable {
        let view: AppShareTerminalView
        let bookFold: CGRect?
        let simulatedBookFold: CGRect?
        func makeUIView(context: Context) -> AppShareTerminalView {
            updateUIView(view, context: context)
            return view
        }
        func updateUIView(_ view: AppShareTerminalView, context: Context) {
            if view.simulatedBookFold != simulatedBookFold { view.simulatedBookFold = simulatedBookFold }
            view.bookFold = bookFold
        }
    }
}
