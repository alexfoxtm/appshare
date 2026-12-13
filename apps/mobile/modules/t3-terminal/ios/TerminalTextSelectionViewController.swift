import UIKit

final class TerminalTextSelectionViewController: UIViewController {
  private var text: String
  private let font: UIFont
  private let allowsCopy: Bool
  private weak var textView: SelectionTextView?

  init(text: String, font: UIFont, allowsCopy: Bool = true) {
    self.text = text
    self.font = font
    self.allowsCopy = allowsCopy
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    return nil
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "Terminal text"
    view.backgroundColor = .systemBackground

    if allowsCopy {
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        title: "Copy All", style: .plain, target: self, action: #selector(copyAll))
    }
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .done, target: self, action: #selector(close))

    let textView = SelectionTextView()
    textView.allowsCopy = allowsCopy
    textView.text = text
    textView.font = font
    textView.textColor = .label
    textView.backgroundColor = .systemBackground
    textView.isEditable = false
    textView.isSelectable = true
    self.textView = textView
    // Login flows print auth URLs; tapping one opens it. A private AppShare
    // selection never detects links: nothing in the sheet may act on the text.
    textView.dataDetectorTypes = allowsCopy ? .link : []
    // Dragging is another export path; a private selection keeps its text in place.
    if !allowsCopy { textView.textDragInteraction?.isEnabled = false }
    textView.accessibilityLabel = "Terminal output"
    textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
    textView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(textView)

    NSLayoutConstraint.activate([
      textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
  }

  @objc
  private func copyAll() {
    UIPasteboard.general.string = text
    close()
  }

  /// Drops the retained terminal snapshot before dismissal; a private
  /// selection must not keep its text alive after the owner retires.
  func discardContent() {
    text = ""
    textView?.text = ""
  }

  @objc
  private func close() {
    dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
  }
}

private final class SelectionTextView: UITextView {
  var allowsCopy = true

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    // Without copy, no edit action may carry terminal text out of this sheet.
    guard allowsCopy else { return false }
    return super.canPerformAction(action, withSender: sender)
  }
}
