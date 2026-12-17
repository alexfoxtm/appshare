import UIKit
import VisionKit

/// Why a Select text still ended. Every case is a privacy event: the frame is
/// gone afterwards, never paused or kept for a later resume.
enum MirrorTextSelectionEnd: CaseIterable {
  case left
  case shareEnded
  case macLocked
  case controlChanged
  case ownerChanged
  case displayChanged
  case windowChanged
  case backgrounded
  case pairingRemoved
}

/// The frozen picture Select text shows: the frame that was on screen, kept in
/// memory only, over the live one. VisionKit's own interaction supplies the
/// system text selection and data detectors; this view adds only the still,
/// its Done way out and the reading order.
///
/// Nothing here writes, logs or sends the frame. `handle` is the one exit:
/// every drop event clears the image and its analysis in the same turn, and a
/// late analysis of an older still can never install itself afterwards.
final class MirrorTextSelectionView: UIView {
  /// Text selection needs VisionKit's analyzer. Where it is unsupported the
  /// menu row is not offered at all.
  nonisolated static var isSupported: Bool { ImageAnalyzer.isSupported }

  private let still = UIImageView()
  private let interaction = ImageAnalysisInteraction()
  private let done = UIButton(type: .system)
  private let notice = UILabel()
  private var analysis: Task<Void, Never>?
  private var analyzed: UInt64?
  private var generation: UInt64 = 0
  private var pictureFrame = CGRect.zero

  /// The person ended the still themselves (Done or the escape gesture): the
  /// host restores its own state here. The frame is already gone when it runs.
  var onEnd: ((MirrorTextSelectionEnd) -> Void)?

  private(set) var isShowing = false

  /// Whether any part of the still's frame is still held. Every drop must
  /// make this false.
  var holdsFrame: Bool { still.image != nil || interaction.analysis != nil }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    isUserInteractionEnabled = false
    clipsToBounds = true
    accessibilityViewIsModal = true

    still.contentMode = .scaleToFill
    still.isUserInteractionEnabled = true
    still.addInteraction(interaction)
    interaction.preferredInteractionTypes = [.textSelection, .dataDetectors]
    // The still is the picture: no Live Text button or quick-action chrome
    // over it. The selection's own edit menu still works.
    interaction.setSupplementaryInterfaceHidden(true, animated: false)
    addSubview(still)

    var configuration = UIButton.Configuration.filled()
    configuration.title = "Done"
    configuration.baseBackgroundColor = UIColor(white: 0.08, alpha: 0.82)
    configuration.baseForegroundColor = .white
    configuration.cornerStyle = .capsule
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      incoming in
      var next = incoming
      next.font = UIFont.preferredFont(forTextStyle: .headline)
      return next
    }
    done.configuration = configuration
    done.accessibilityHint =
      "Returns to the live picture. The Mac receives no touches or keys while this is shown."
    done.addTarget(self, action: #selector(donePressed), for: .touchUpInside)
    addSubview(done)

    notice.text = "No text found."
    notice.font = UIFont.preferredFont(forTextStyle: .body)
    notice.adjustsFontForContentSizeCategory = true
    notice.textColor = .white
    notice.textAlignment = .center
    notice.numberOfLines = 0
    notice.backgroundColor = UIColor(white: 0.08, alpha: 0.82)
    notice.layer.cornerRadius = 12
    notice.clipsToBounds = true
    notice.isHidden = true
    notice.isAccessibilityElement = true
    addSubview(notice)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Freezes one frame over the picture. The image is held by this view and
  /// its analysis only; a caller never hands it on to JavaScript.
  @discardableResult
  func show(image: CGImage, pictureFrame: CGRect) -> Bool {
    guard !isShowing else { return false }
    isShowing = true
    generation &+= 1
    isHidden = false
    isUserInteractionEnabled = true
    still.image = UIImage(cgImage: image)
    place(pictureFrame: pictureFrame)
    notice.isHidden = true
    interaction.analysis = nil
    UIAccessibility.post(notification: .screenChanged, argument: done)
    UIAccessibility.post(
      notification: .announcement,
      argument: "Text from the Mac's picture. The Mac receives nothing until you tap Done.")
    // Offline probes run outside a window: no analysis is started there, and
    // the frame rules are what they check.
    if window != nil { startAnalysis(image: image, generation: generation) }
    return true
  }

  /// Puts the still over the picture rectangle it froze.
  func place(pictureFrame: CGRect) {
    self.pictureFrame = pictureFrame
    still.frame = pictureFrame
    setNeedsLayout()
  }

  /// Ends the still at once. True only for the call that ended it.
  @discardableResult
  func handle(_ event: MirrorTextSelectionEnd) -> Bool {
    guard isShowing else { return false }
    end()
    return true
  }

  private func end() {
    isShowing = false
    generation &+= 1
    analysis?.cancel()
    analysis = nil
    interaction.analysis = nil
    still.image = nil
    isHidden = true
    isUserInteractionEnabled = false
    notice.isHidden = true
    if isFirstResponder { resignFirstResponder() }
    UIAccessibility.post(notification: .layoutChanged, argument: nil)
  }

  private func startAnalysis(image: CGImage, generation: UInt64) {
    guard analyzed != generation else { return }
    analyzed = generation
    analysis?.cancel()
    analysis = Task { @MainActor [weak self] in
      let analyzer = ImageAnalyzer()
      let configuration = ImageAnalyzer.Configuration([.text, .machineReadableCode])
      guard let result = try? await analyzer.analyze(
        image, orientation: .up, configuration: configuration)
      else { return }
      // The still may have ended while the analyzer ran: an older frame's
      // result never lands on a newer one.
      guard let self, self.isShowing, self.generation == generation else { return }
      self.interaction.analysis = result
      if !result.hasResults(for: .text) { self.notice.isHidden = false }
      self.setNeedsLayout()
    }
  }

  @objc private func donePressed() {
    onEnd?(.left)
  }

  override func accessibilityPerformEscape() -> Bool {
    guard isShowing else { return false }
    onEnd?(.left)
    return true
  }

  override var canBecomeFirstResponder: Bool { isShowing }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    // Nothing typed here reaches the Mac: Escape is the only key with a job.
    if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) { onEnd?(.left) }
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {}

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard isShowing, window != nil, let image = still.image?.cgImage else { return }
    startAnalysis(image: image, generation: generation)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    still.frame = pictureFrame
    let safe = safeAreaInsets
    let inset: CGFloat = 12
    let doneSize = done.sizeThatFits(
      CGSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude))
    done.frame = CGRect(
      x: bounds.width - safe.right - inset - doneSize.width, y: safe.top + inset,
      width: doneSize.width, height: doneSize.height)
    guard !notice.isHidden else { return }
    let maxWidth = max(0, bounds.width - safe.left - safe.right - 2 * inset)
    let text = notice.sizeThatFits(
      CGSize(width: maxWidth - 24, height: CGFloat.greatestFiniteMagnitude))
    let width = min(maxWidth, text.width + 24)
    notice.frame = CGRect(
      x: (bounds.width - width) / 2, y: done.frame.maxY + 8, width: width,
      height: text.height + 16)
  }
}
