import ExpoModulesCore
import Foundation
import UIKit


private enum TerminalInputSequence {
  /// Terminal Enter is carriage return. Sending line feed instead is Ctrl+J,
  /// which raw-mode TUIs may interpret as the literal J key.
  static let carriageReturn = "\r"

  static func normalizingReturn(_ input: String) -> String {
    switch input {
    case "\n", "\r\n":
      return carriageReturn
    default:
      return input
    }
  }
}

private final class TerminalInputField: UITextField {
  var onDeleteBackward: (() -> Void)?
  var onInsert: ((String) -> Void)?
  var onPaste: (() -> Void)?
  /// The shown terminal's DECCKM at press time; the field never guesses it.
  var cursorKeysApplication: (() -> Bool)?

  private static let hardwareKeyCommands = TerminalHardwareKeyEncoder.makeKeyCommands(
    action: #selector(handleHardwareKeyCommand(_:))
  )

  // While an IME composes, arrows, Tab and Escape pick or cancel candidates instead.
  override var keyCommands: [UIKeyCommand]? {
    markedTextRange == nil ? Self.hardwareKeyCommands : nil
  }

  override func deleteBackward() {
    // With retained text after the caret, deleting the sentinel would make the diff erase the
    // character before that text; with nothing before the caret, Backspace does nothing.
    if markedTextRange == nil, let selection = selectedTextRange, selection.isEmpty,
      text?.hasPrefix(T3TerminalView.inputSentinel) == true,
      offset(from: beginningOfDocument, to: selection.start) == 1,
      offset(from: selection.start, to: endOfDocument) > 0 {
      return
    }
    // Backspace edits marked or committed field text first; the field diff sends that DEL.
    if markedTextRange == nil, !hasText {
      onDeleteBackward?()
    }
    super.deleteBackward()
  }

  // System pastes must bypass typed input to preserve paste encoding and chunking.
  override func paste(_ sender: Any?) {
    // Commit an in-progress composition first so it reaches the PTY ahead of the paste.
    if markedTextRange != nil {
      unmarkText()
      sendActions(for: .editingChanged)
    }
    onPaste?()
  }

  @objc
  private func handleHardwareKeyCommand(_ command: UIKeyCommand) {
    guard let input = command.input else { return }
    guard let sequence = TerminalHardwareKeyEncoder.sequence(
      input: input,
      modifiers: command.modifierFlags,
      cursorKeysApplication: cursorKeysApplication?() ?? false
    ) else { return }
    onInsert?(sequence)
  }
}

private extension UIColor {
  convenience init(hexString: String) {
    let sanitized = hexString.replacingOccurrences(of: "#", with: "")
    let value = Int(sanitized, radix: 16) ?? 0
    self.init(
      red: CGFloat((value >> 16) & 0xFF) / 255,
      green: CGFloat((value >> 8) & 0xFF) / 255,
      blue: CGFloat(value & 0xFF) / 255,
      alpha: 1
    )
  }
}

public final class T3TerminalView: ExpoView, UITextFieldDelegate, UIEditMenuInteractionDelegate {
  /// Native-only host mode for an approved local terminal: the renderer,
  /// scrolling, selection and measured grid stay T3's, while input, resize and
  /// focus go to native sinks instead of JS events. No text, buffer, capture or
  /// clipboard payload crosses to JS in this mode.
  public struct NativeMode {
    public var onInput: (Data) -> Void
    /// VT replies (device reports, cursor position) are protocol traffic, not
    /// user input: they never consume a one-shot modifier.
    public var onReply: (Data) -> Void
    public var onResize: (_ cols: Int, _ rows: Int) -> Void
    public var onFocusRequest: () -> Void
    /// The local selection sheet is about to appear; the owner drops focus and
    /// any composition first.
    public var withSelectionOwner: (@MainActor () -> Void) -> Void
    public var onSurfaceFailure: () -> Void

    public init(
      onInput: @escaping (Data) -> Void, onReply: @escaping (Data) -> Void = { _ in },
      onResize: @escaping (_ cols: Int, _ rows: Int) -> Void,
      onFocusRequest: @escaping () -> Void, withSelectionOwner: @escaping (@MainActor () -> Void) -> Void,
      onSurfaceFailure: @escaping () -> Void
    ) {
      self.onInput = onInput
      self.onReply = onReply
      self.onResize = onResize
      self.onFocusRequest = onFocusRequest
      self.withSelectionOwner = withSelectionOwner
      self.onSurfaceFailure = onSurfaceFailure
    }
  }

  private static let minimumVerticalScrollStepPoints: CGFloat = 18
  private static let verticalScrollStepMultiplier: CGFloat = 1.15

  private let terminalViewport = VTTerminalViewport()
  /// The viewport's leading constraint: the host's text margin lives here so
  /// the renderer's own grid, cursor and coordinate reads all start from it.
  private var viewportLeading: NSLayoutConstraint?
  /// The viewport's top constraint: the same readable margin on the top edge,
  /// so the first row's glyphs are never clipped by the glass.
  private var viewportTop: NSLayoutConstraint?

  private let inputField = TerminalInputField()
  private let focusTapGesture = UITapGestureRecognizer()
  private let scrollPanGesture = UIPanGestureRecognizer()
  private let editMenuGesture = UILongPressGestureRecognizer()
  private lazy var editMenuInteraction = UIEditMenuInteraction(delegate: self)
  private var lastViewportSize: CGSize = .zero
  private var lastContentScale: CGFloat = 0
  private var lastReportedGrid: (cols: Int, rows: Int)?
  private var lastAppliedBuffer = ""
  private var streamedOutput: TerminalOutputBuffer?
  private var pendingVerticalScrollPoints: CGFloat = 0
  private var menuText: String?
  /// The local selection sheet, dismissed and wiped with its exact owner.
  private weak var presentedSelection: UINavigationController?
  private var nativeMode: NativeMode?
  private var nativeSuspended = false
  public var isNativeMode: Bool { nativeMode != nil }

  /// The renderer's measured cell height in points, or nil outside native
  /// mode or before a real resize. The host's row budget uses it instead of a
  /// font-size estimate.
  public var nativeCellHeight: CGFloat? {
    guard nativeMode != nil else { return nil }
    return terminalViewport.cellSizeInPoints?.height
  }

  /// The visible lines for VoiceOver, or nil outside native mode, before a
  /// surface exists or while it is wiped. The host owns the element and its
  /// rate; this only reads the renderer's current screen on demand.
  public func nativeAccessibilityText() -> String? {
    guard nativeMode != nil, !nativeSuspended, hasSurface else { return nil }
    return terminalViewport.viewportText()
  }

  /// DECCKM of the shown terminal: arrows are SS3 in application mode.
  public var applicationCursorKeys: Bool { terminalViewport.applicationCursorKeys }

  /// Mode 2004 as the remote program set it, for the paste encoder's framing.
  public var nativeBracketedPasteEnabled: Bool {
    guard nativeMode != nil, !nativeSuspended else { return false }
    return terminalViewport.isBracketedPasteEnabled
  }

  /// Encodes clipboard text through the renderer's own paste rules (bracketed
  /// framing for mode 2004, the library's control strip otherwise). Native mode
  /// only; the text is not stored on the view.
  public func encodeNativePaste(_ text: String) -> Data? {
    guard nativeMode != nil, !nativeSuspended else { return nil }
    return terminalViewport.encodePaste(text)
  }

  // The keyboard stops repeating a held delete once nothing precedes the caret, so the field
  // always starts with this invisible character; deleting it sends DEL and puts it back.
  fileprivate static let inputSentinel = "\u{200B}"
  private var sentInput = ""

  private var surfaceCreationFailed = false
  private var backgroundColorValue = UIColor(hexString: "#24292e")

  let onInput = EventDispatcher()
  let onResize = EventDispatcher()
  let onCapture = EventDispatcher()
  let onPaste = EventDispatcher()
  let onModes = EventDispatcher()
  private var lastReportedCursorKeysApplication: Bool?
  var captureRequest: Double = 0 {
    didSet {
      // Capture is a JS payload path; native mode has no capture event.
      guard nativeMode == nil else { return }
      guard captureRequest > 0, captureRequest != oldValue else { return }
      let text = readViewportText() ?? ""
      // Android joins snapshot rows with "\n" and trims each row's trailing whitespace, so do
      // the same here: identical terminal content must capture identically on both platforms.
      let normalized = text.split(separator: "\n", omittingEmptySubsequences: false)
        .map { row -> String in
          var line = String(row)
          // Kotlin's trimEnd only strips ASCII whitespace; match it exactly.
          while let last = line.last, last.isASCII && last.isWhitespace { line.removeLast() }
          return line
        }
        .joined(separator: "\n")
      onCapture(["text": normalized])
    }
  }

  var terminalKey: String = "" {
    didSet {
      accessibilityIdentifier = "t3-terminal-\(terminalKey)"
      if oldValue != terminalKey, nativeMode == nil {
        resetSurface()
      }
    }
  }

  // Expo sets a batch's props in no fixed order, so the buffer waits for the whole batch:
  // output fed before the same batch's sharedGrid lands would be drawn, and clipped, at the
  // previous grid.
  var initialBuffer: String = "" {
    didSet {
      hasPendingBuffer = true
    }
  }
  private var hasPendingBuffer = false

  // The PTY grid shared by every attached client, or empty before the server reports one.
  // The surface draws this grid so its wrapping and cursor match the PTY; the view's own
  // fit still goes out through onResize.
  var sharedGrid: [Int] = [] {
    didSet {
      guard oldValue != sharedGrid else { return }
      resizeSurface()
    }
  }

  /// The readable margin before the first text column, in points. The viewport
  /// takes it on its leading side, so the grid fit, the cursor and every
  /// coordinate read share the same origin; the other sides keep their own.
  public var contentInsetLeft: CGFloat = 0 {
    didSet {
      guard oldValue != contentInsetLeft else { return }
      viewportLeading?.constant = max(0, contentInsetLeft)
      setNeedsLayout()
    }
  }

  /// The readable margin above the first text row, in points. Like the leading
  /// inset it lives on the viewport itself, so the grid fit, the cursor and
  /// every coordinate read share one origin; each side is its own inset.
  public var contentInsetTop: CGFloat = 0 {
    didSet {
      guard oldValue != contentInsetTop else { return }
      viewportTop?.constant = max(0, contentInsetTop)
      setNeedsLayout()
    }
  }

  var fontSize: CGFloat = 10 {
    didSet {
      guard oldValue != fontSize else { return }
      inputField.font = terminalMonoFont(family: fontFamily, size: max(fontSize, 13))
      applyConfigInPlace()
    }
  }

  /// A React Native family name; `ui-monospace` selects the system monospace font.
  var fontFamily: String = "ui-monospace" {
    didSet {
      guard oldValue != fontFamily else { return }
      inputField.font = terminalMonoFont(family: fontFamily, size: max(fontSize, 13))
      applyConfigInPlace()
    }
  }

  var focusRequest: Double = 0 {
    didSet {
      guard nativeMode == nil, oldValue != focusRequest else { return }
      DispatchQueue.main.async { [weak self] in
        self?.requestKeyboardFocus()
      }
    }
  }

  var readOnly = false {
    didSet {
      if readOnly {
        inputField.resignFirstResponder()
      }
    }
  }

  var autoFocus = true {
    didSet {
      guard nativeMode == nil, oldValue != autoFocus else { return }
      if autoFocus {
        requestKeyboardFocus()
      } else {
        inputField.resignFirstResponder()
      }
    }
  }

  // Colors arrive through themeConfig and the hex props; the scheme stays for contract parity.
  var appearanceScheme: String = "dark"

  var themeConfig: String = "" {
    didSet {
      guard oldValue != themeConfig else { return }
      applyConfigInPlace()
    }
  }

  var backgroundColorHex: String = "#24292e" {
    didSet {
      backgroundColorValue = UIColor(hexString: backgroundColorHex)
      applyTheme()
    }
  }

  var foregroundColorHex: String = "#d1d5da" {
    didSet {
      updateVTTheme()
    }
  }
  var mutedForegroundColorHex: String = "#959da5"

  public required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    terminalViewport.onReply = { [weak self] reply in
      self?.emitInput(reply, fromUser: false)
    }

    applyTheme()
    clipsToBounds = true
    // The real scale arrives with the window; layoutSubviews corrects it.
    contentScaleFactor = traitCollection.displayScale

    terminalViewport.clipsToBounds = true
    terminalViewport.contentScaleFactor = contentScaleFactor
    terminalViewport.translatesAutoresizingMaskIntoConstraints = false
    terminalViewport.isUserInteractionEnabled = true

    inputField.delegate = self
    inputField.backgroundColor = UIColor.clear
    inputField.textColor = UIColor.clear
    inputField.tintColor = UIColor.clear
    inputField.font = terminalMonoFont(family: fontFamily, size: max(fontSize, 13))
    inputField.placeholder = ""
    inputField.autocorrectionType = .no
    inputField.autocapitalizationType = .none
    inputField.spellCheckingType = .no
    inputField.smartDashesType = .no
    inputField.smartQuotesType = .no
    inputField.smartInsertDeleteType = .no
    inputField.returnKeyType = .send
    inputField.keyboardType = .default
    inputField.enablesReturnKeyAutomatically = false
    inputField.translatesAutoresizingMaskIntoConstraints = false
    inputField.alpha = 0.02
    inputField.isAccessibilityElement = false
    inputField.accessibilityElementsHidden = true
    inputField.addTarget(self, action: #selector(handleInputEditingDidBegin), for: .editingDidBegin)
    inputField.addTarget(self, action: #selector(handleInputEditingChanged), for: .editingChanged)
    inputField.onDeleteBackward = { [weak self] in
      self?.emitInput("\u{7F}")
    }
    inputField.onInsert = { [weak self] data in
      self?.emitInput(data)
      self?.resetInputField()
    }
    inputField.onPaste = { [weak self] in
      self?.emitPaste()
    }
    inputField.cursorKeysApplication = { [weak self] in
      self?.terminalViewport.applicationCursorKeys ?? false
    }

    focusTapGesture.addTarget(self, action: #selector(handleViewportTap))
    terminalViewport.addGestureRecognizer(focusTapGesture)
    scrollPanGesture.addTarget(self, action: #selector(handleViewportPan(_:)))
    scrollPanGesture.maximumNumberOfTouches = 1
    scrollPanGesture.cancelsTouchesInView = false
    terminalViewport.addGestureRecognizer(scrollPanGesture)
    editMenuGesture.addTarget(self, action: #selector(handleViewportLongPress(_:)))
    terminalViewport.addGestureRecognizer(editMenuGesture)
    terminalViewport.addInteraction(editMenuInteraction)
    focusTapGesture.require(toFail: editMenuGesture)

    addSubview(terminalViewport)
    addSubview(inputField)

    let viewportLeading = terminalViewport.leadingAnchor.constraint(equalTo: leadingAnchor)
    self.viewportLeading = viewportLeading
    let viewportTop = terminalViewport.topAnchor.constraint(equalTo: topAnchor)
    self.viewportTop = viewportTop
    NSLayoutConstraint.activate([
      viewportLeading,
      terminalViewport.trailingAnchor.constraint(equalTo: trailingAnchor),
      viewportTop,
      terminalViewport.bottomAnchor.constraint(equalTo: bottomAnchor),

      inputField.trailingAnchor.constraint(equalTo: trailingAnchor),
      inputField.topAnchor.constraint(equalTo: bottomAnchor, constant: 8),
      inputField.widthAnchor.constraint(equalToConstant: 1),
      inputField.heightAnchor.constraint(equalToConstant: 1),
    ])
  }

  deinit {
    destroySurface()
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    updateContentScale()

    let viewportSize = terminalViewport.bounds.size
    if !hasSurface {
      createSurfaceIfPossible()
    }

    guard viewportSize != lastViewportSize || contentScaleFactor != lastContentScale else {
      return
    }

    lastViewportSize = viewportSize
    lastContentScale = contentScaleFactor
    resizeSurface()
  }

  public override func didMoveToWindow() {
    super.didMoveToWindow()

    guard nativeMode == nil, window != nil, autoFocus else { return }
    DispatchQueue.main.async { [weak self] in
      self?.requestKeyboardFocus()
    }
  }

  // The space-bar trackpad can move the caret; typing before the sentinel would send it to the PTY.
  public func textFieldDidChangeSelection(_ textField: UITextField) {
    guard textField.markedTextRange == nil,
      textField.text?.hasPrefix(Self.inputSentinel) == true,
      let selection = textField.selectedTextRange,
      let afterSentinel = textField.position(from: textField.beginningOfDocument, offset: 1),
      textField.compare(selection.start, to: afterSentinel) == .orderedAscending
    else { return }
    let end = textField.compare(selection.end, to: afterSentinel) == .orderedAscending ? afterSentinel : selection.end
    textField.selectedTextRange = textField.textRange(from: afterSentinel, to: end)
  }

  public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    // Return during a composition commits it; that is not Enter.
    guard textField.markedTextRange == nil else { return false }
    emitInput(TerminalInputSequence.carriageReturn)
    resetInputField()
    return false
  }

  @objc
  private func handleViewportTap() {
    requestKeyboardFocus()
  }

  private func readViewportText() -> String? {
    return terminalViewport.viewportText()
  }

  @objc
  private func handleViewportPan(_ gesture: UIPanGestureRecognizer) {
    guard hasSurface else { return }

    switch gesture.state {
    case .began:
      pendingVerticalScrollPoints = 0
      gesture.setTranslation(.zero, in: terminalViewport)
    case .changed:
      let translation = gesture.translation(in: terminalViewport)
      let stepSize = max(
        fontSize * Self.verticalScrollStepMultiplier,
        Self.minimumVerticalScrollStepPoints
      )
      let totalVerticalPoints = pendingVerticalScrollPoints + translation.y
      let verticalSteps = Int(totalVerticalPoints / stepSize)
      pendingVerticalScrollPoints = totalVerticalPoints - (CGFloat(verticalSteps) * stepSize)

      guard verticalSteps != 0 else {
        gesture.setTranslation(.zero, in: terminalViewport)
        return
      }

      let location = gesture.location(in: terminalViewport)
      if let input = terminalViewport.scrollInput(rows: -verticalSteps, at: location) {
        emitInput(input)
      }
      gesture.setTranslation(.zero, in: terminalViewport)
    default:
      pendingVerticalScrollPoints = 0
      gesture.setTranslation(.zero, in: terminalViewport)
    }
  }

  // Korean keyboards build a syllable by replacing the committed character before the cursor,
  // so the field keeps what was sent and each change goes out as DELs plus the new suffix.
  // Scalars, not Characters: a Thai or Indic mark joins the previous grapheme, and resending
  // that grapheme after one DEL would leave its base twice in a code-point line editor.
  @objc
  private func handleInputEditingChanged() {
    guard inputField.markedTextRange == nil else { return }
    let text = inputField.text ?? ""
    let fieldScalars = text.unicodeScalars
    let sentScalars = sentInput.unicodeScalars
    let commonCount = zip(fieldScalars, sentScalars).prefix { $0.0 == $0.1 }.count
    let unsent = String(String.UnicodeScalarView(sentScalars.dropFirst(commonCount)))
    let added = String(String.UnicodeScalarView(fieldScalars.dropFirst(commonCount)))
    // Some software keyboards deliver Return as an inserted newline instead of textFieldShouldReturn.
    emitInput(String(repeating: "\u{7F}", count: unsent.count) + TerminalInputSequence.normalizingReturn(added))
    sentInput = text
    // A Hangul syllable never spans whitespace; past the cap, keep the last character to compose onto.
    if text.isEmpty || text.last?.isWhitespace == true {
      resetInputField()
    } else if text.count > 64 {
      let last = Self.inputSentinel + String(text.suffix(1))
      inputField.text = last
      sentInput = last
    }
  }

  @objc
  private func handleViewportLongPress(_ gesture: UILongPressGestureRecognizer) {
    guard gesture.state == .began else { return }
    // Native mode keeps T3's local selection, but without export, paste, link
    // detection or a focused text field to observe.
    // Freeze the text the user pressed on; output keeps streaming while the menu is open.
    menuText = terminalViewport.viewportText(unwrap: true).flatMap {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
    }
    guard menuText != nil || canPaste else { return }
    editMenuInteraction.presentEditMenu(
      with: UIEditMenuConfiguration(identifier: nil, sourcePoint: gesture.location(in: terminalViewport))
    )
  }

  public func editMenuInteraction(
    _ interaction: UIEditMenuInteraction,
    menuFor configuration: UIEditMenuConfiguration,
    suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    // Native AppShare mode offers local selection only: no paste and no export.
    // The hidden input field would otherwise add actions such as Scan Text or Writing Tools.
    // Keep the system Paste command: unlike a custom action, it reads without a paste prompt.
    var children: [UIMenuElement] = []
    if nativeMode == nil {
      children = Self.pasteCommand(in: suggestedActions).map { [$0] } ?? []
    }
    if menuText != nil {
      children.append(
        UIAction(title: "Select Text", image: UIImage(systemName: "text.cursor")) { [weak self] _ in
          self?.presentCurrentTextSelection()
        })
    }
    return children.isEmpty ? nil : UIMenu(children: children)
  }

  /// Resolve the menu action against the owner state at tap time: retirement
  /// clears the snapshot, and a suspended owner has no current one to present.
  private func presentCurrentTextSelection() {
    if let nativeMode {
      nativeMode.withSelectionOwner { [weak self] in
        guard let self, !self.nativeSuspended, let text = self.menuText else { return }
        self.presentTextSelection(text)
      }
    } else if let text = menuText {
      presentTextSelection(text)
    }
  }

  private func presentTextSelection(_ text: String) {
    guard !nativeSuspended, let window else { return }
    var responder: UIResponder? = self
    while let current = responder, !(current is UIViewController) {
      responder = current.next
    }
    guard let presenter = responder as? UIViewController,
      presenter.viewIfLoaded?.window === window,
      presenter.presentedViewController == nil,
      !presenter.isBeingPresented,
      !presenter.isBeingDismissed,
      presenter.transitionCoordinator == nil
    else { return }

    inputField.resignFirstResponder()
    let controller = TerminalTextSelectionViewController(
      text: text, font: terminalMonoFont(family: fontFamily, size: max(fontSize, 14)),
      allowsCopy: nativeMode == nil)
    let navigation = UINavigationController(rootViewController: controller)
    navigation.modalPresentationStyle = .pageSheet
    presentedSelection = navigation
    // Drop the private responder's focus and composition before the sheet
    // shows terminal text.
    presenter.present(navigation, animated: !UIAccessibility.isReduceMotionEnabled)
  }

  /// Dismiss and wipe the local selection sheet on exact-owner exit.
  public func dismissNativeSelection() {
    guard nativeMode != nil else { return }
    menuText = nil
    editMenuInteraction.dismissMenu()
    guard let presentedSelection else { return }
    self.presentedSelection = nil
    // Drop the snapshot before dismissing: the sheet outlives this call and
    // must not retain terminal text after its owner retires.
    (presentedSelection.viewControllers.first as? TerminalTextSelectionViewController)?.discardContent()
    presentedSelection.dismiss(animated: false)
  }

  private static func pasteCommand(in elements: [UIMenuElement]) -> UIMenuElement? {
    for element in elements {
      if let command = element as? UICommand,
         command.action == #selector(UIResponderStandardEditActions.paste(_:)) {
        return command
      }
      if let menu = element as? UIMenu, let command = pasteCommand(in: menu.children) {
        return command
      }
    }
    return nil
  }

  public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(UIResponderStandardEditActions.paste(_:)) {
      return canPaste
    }
    return super.canPerformAction(action, withSender: sender)
  }

  public override func paste(_ sender: Any?) {
    guard nativeMode == nil else { return }
    emitPaste()
  }

  private var canPaste: Bool {
    nativeMode == nil && !readOnly && UIPasteboard.general.hasStrings
  }

  @objc
  private func handleInputEditingDidBegin() {
    // A composition abandoned by losing focus must not reach the PTY with the next keystroke.
    resetInputField()
  }

  func resetInputField() {
    inputField.text = Self.inputSentinel
    sentInput = Self.inputSentinel
  }

  private var hasSurface: Bool {
    terminalViewport.hasTerminal
  }

  private func createSurfaceIfPossible() {
    guard !nativeSuspended, !hasSurface, !surfaceCreationFailed,
      terminalViewport.bounds.width > 0, terminalViewport.bounds.height > 0
    else { return }
    guard terminalViewport.start() else {
      surfaceCreationFailed = true
      nativeMode?.onSurfaceFailure()
      return
    }
    updateVTTheme()
    resizeSurface()
    if nativeMode != nil {
      return
    }
    if let streamedOutput {
      feedData(streamedOutput.data)
    } else if !hasPendingBuffer {
      feedBuffer(initialBuffer)
    }
  }

  private func resetSurface() {
    destroySurface()
    lastAppliedBuffer = ""
    lastViewportSize = .zero
    lastContentScale = 0
    lastReportedGrid = nil
    lastReportedCursorKeysApplication = nil
    surfaceCreationFailed = false
    setNeedsLayout()
  }

  private func applyConfigInPlace() {
    updateVTTheme()
    resizeSurface()
  }

  private func updateVTTheme() {
    terminalViewport.applyTheme(
      foreground: foregroundColorHex, background: backgroundColorHex, config: themeConfig)
  }

  private func destroySurface() {
    terminalViewport.reset()
  }

  func applyPendingBuffer() {
    guard nativeMode == nil else { return }
    guard hasPendingBuffer else { return }
    hasPendingBuffer = false
    applyRemoteBuffer(initialBuffer)
  }

  private func applyRemoteBuffer(_ buffer: String) {
    guard streamedOutput == nil else { return }
    guard hasSurface else {
      createSurfaceIfPossible()
      return
    }

    if buffer.isEmpty {
      feedData(Data("\u{1B}[3J\u{1B}[H\u{1B}[2J".utf8))
      lastAppliedBuffer = ""
      return
    }

    if buffer.hasPrefix(lastAppliedBuffer) {
      let suffix = String(buffer.dropFirst(lastAppliedBuffer.count))
      feedData(Data(suffix.utf8))
      lastAppliedBuffer = buffer
      return
    }

    resetSurface()
    createSurfaceIfPossible()
  }

  func writeOutput(_ data: String, reset: Bool) {
    let output = streamedOutput ?? TerminalOutputBuffer()
    let bytes = Data(data.utf8)
    output.write(bytes, reset: reset)
    streamedOutput = output
    if reset {
      resetSurface()
    } else if !hasSurface {
      createSurfaceIfPossible()
    } else {
      feedData(bytes)
    }
  }

  private func feedBuffer(_ buffer: String) {
    guard !buffer.isEmpty else { return }
    feedData(Data(buffer.utf8))
    lastAppliedBuffer = buffer
  }

  private func feedData(_ data: Data) {
    terminalViewport.feed(data)
    reportModesIfChanged()
  }

  /// The strip draws outside the VT, so a mode change must reach it. Only the
  /// JS surface hears it; a native host reads the mode directly at press time.
  private func reportModesIfChanged() {
    guard nativeMode == nil else { return }
    let application = terminalViewport.applicationCursorKeys
    guard lastReportedCursorKeysApplication != application else { return }
    lastReportedCursorKeysApplication = application
    onModes(["cursorKeys": application ? "application" : "normal"])
  }

  private func resizeSurface() {
    guard hasSurface else { return }
    let font = terminalMonoFont(family: fontFamily, size: max(fontSize, 1))
    let fitted = terminalViewport.resize(
      font: font, scale: max(contentScaleFactor, 1), sharedGrid: sharedGrid)
    emitResize(cols: fitted.cols, rows: fitted.rows)
  }

  private func emitEstimatedResize() {
    guard bounds.width > 0, bounds.height > 0 else { return }

    let cellWidth = max(fontSize * 0.62, 1)
    let cellHeight = max(fontSize * 1.35, 1)
    let cols = max(20, min(400, Int(bounds.width / cellWidth)))
    let terminalHeight = max(bounds.height, 0)
    let rows = max(5, min(200, Int(terminalHeight / cellHeight)))
    emitResize(cols: cols, rows: rows)
  }

  private func emitResize(cols: Int, rows: Int) {
    guard lastReportedGrid?.cols != cols || lastReportedGrid?.rows != rows else {
      return
    }

    lastReportedGrid = (cols, rows)
    if let nativeMode {
      nativeMode.onResize(cols, rows)
      return
    }
    onResize([
      "cols": cols,
      "rows": rows,
    ])
  }

  private func updateContentScale() {
    // The trait collection follows the scene the view is in, which matters once
    // iPhone apps run resizable and on external displays; UIScreen.main does not.
    let scale = traitCollection.displayScale
    if contentScaleFactor != scale {
      contentScaleFactor = scale
    }
  }

  private func requestKeyboardFocus() {
    if let nativeMode {
      guard window != nil, !readOnly else { return }
      nativeMode.onFocusRequest()
      return
    }
    guard window != nil, !readOnly else { return }
    inputField.becomeFirstResponder()
  }

  private func emitInput(_ data: String, fromUser: Bool = true) {
    guard !readOnly, !data.isEmpty else { return }
    // Ghostty's scroll-to-bottom = keystroke. A viewport left in scrollback stays pinned, so a
    // later clear (ED 3) would leave it below the top of the screen.
    if fromUser { terminalViewport.scrollToBottom() }
    if let nativeMode {
      // User input and VT replies stay separate: only the former may consume
      // a one-shot modifier in the host.
      if fromUser {
        nativeMode.onInput(Data(data.utf8))
      } else {
        nativeMode.onReply(Data(data.utf8))
      }
      return
    }
    onInput(["data": data])
  }

  private func emitPaste() {
    guard nativeMode == nil else { return }
    guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
    terminalViewport.scrollToBottom()
    onPaste(["text": text])
  }

  private func applyTheme() {
    backgroundColor = backgroundColorValue
    terminalViewport.backgroundColor = backgroundColorValue
    updateVTTheme()
  }

  // MARK: - Native-only host

  /// Enters the private native mode used by an approved local terminal host.
  /// The T3 renderer, scrolling, selection and measured grid stay in place;
  /// JS input, buffer, capture, paste and field observers are bypassed.
  public func enterNativeMode(_ mode: NativeMode, fontSize: CGFloat, fontFamily: String) {
    nativeMode = mode
    self.fontSize = fontSize
    self.fontFamily = fontFamily
    autoFocus = false
    inputField.delegate = nil
    inputField.removeTarget(self, action: nil, for: .allEvents)
    inputField.onDeleteBackward = nil
    inputField.onInsert = nil
    inputField.onPaste = nil
    inputField.removeFromSuperview()
    resetInputField()
    setNeedsLayout()
  }

  public func leaveNativeMode() {
    dismissNativeSelection()
    nativeMode = nil
  }

  /// Feed PTY output straight to the renderer; no JS event and no buffer.
  public func writeNativeOutput(_ data: Data) {
    guard nativeMode != nil, !nativeSuspended, !data.isEmpty else { return }
    if !hasSurface { createSurfaceIfPossible() }
    guard hasSurface else { return }
    feedData(data)
  }

  public func revealNativePrompt() {
    guard nativeMode != nil, !nativeSuspended, hasSurface else { return }
    terminalViewport.scrollToBottom()
  }

  /// Clear scrollback and the visible buffer in the renderer only.
  public func clearNativeOutput() {
    guard nativeMode != nil, !nativeSuspended, hasSurface else { return }
    feedData(Data("\u{1B}[3J\u{1B}[H\u{1B}[2J".utf8))
  }

  /// Wipe the surface on exit; no reattachment follows until an explicit
  /// re-arm of this same view.
  public func wipeNativeOutput() {
    guard nativeMode != nil else { return }
    dismissNativeSelection()
    nativeSuspended = true
    resetSurface()
  }

  /// Re-arms the renderer after a simulated remount of the same view.
  public func resumeNativeOutput() {
    guard nativeMode != nil, nativeSuspended else { return }
    nativeSuspended = false
    setNeedsLayout()
  }

  public func setNativeSharedGrid(cols: Int, rows: Int) {
    guard nativeMode != nil, cols > 0, rows > 0 else { return }
    sharedGrid = [cols, rows]
  }

  public func applyNativeStyle(
    fontSize: CGFloat, fontFamily: String, themeConfig: String, foreground: String,
    background: String, muted: String, appearanceScheme: String
  ) {
    guard nativeMode != nil else { return }
    self.appearanceScheme = appearanceScheme
    self.mutedForegroundColorHex = muted
    self.themeConfig = themeConfig
    self.foregroundColorHex = foreground
    self.backgroundColorHex = background
    self.fontFamily = fontFamily
    self.fontSize = fontSize
    applyConfigInPlace()
  }

}

/// The bundled Nerd Font fallback for prompt symbols (powerline separators,
/// branch/lock icons) the system monospace fonts cannot draw. Keep aligned
/// with the expo-font registration in app.config.ts.
private let terminalSymbolFallbackPostScriptName = "MesloLGS-NF-Regular"

func terminalMonoFont(family: String, size: CGFloat) -> UIFont {
  let base: UIFont
  if family != "ui-monospace", let font = UIFont(name: family, size: size) {
    base = font
  } else {
    base = .monospacedSystemFont(ofSize: size, weight: .regular)
  }
  // Cascade Meslo underneath so prompt symbols render even when the user
  // picks the system font; NSString fallback drawing honours the cascade.
  // The base is rebuilt from the family name on every call, so an appended
  // fallback never accumulates.
  guard base.fontName != terminalSymbolFallbackPostScriptName,
    let fallback = UIFont(name: terminalSymbolFallbackPostScriptName, size: size)
  else { return base }
  var cascade = base.fontDescriptor.object(forKey: .cascadeList) as? [UIFontDescriptor] ?? []
  guard
    !cascade.contains(where: {
      ($0.object(forKey: .name) as? String) == terminalSymbolFallbackPostScriptName
    })
  else { return base }
  cascade.append(fallback.fontDescriptor)
  return UIFont(
    descriptor: base.fontDescriptor.addingAttributes([.cascadeList: cascade]), size: size)
}
