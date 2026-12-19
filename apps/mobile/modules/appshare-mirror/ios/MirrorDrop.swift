import UniformTypeIdentifiers

/// What a drag onto the Mirror may hand over: files, never text.
///
/// A file URL is a file even when the file is text (a .txt dragged from Files).
/// Any other item must be data that is neither text nor a link: a dragged
/// paragraph, rich text or a web address stays text. Pure, so a probe can
/// check it without UIKit.
enum MirrorDrop {
  /// The exact type to load for one dragged item, or nil when it is not a file.
  static func fileType(in identifiers: [String]) -> String? {
    let types = identifiers.compactMap(UTType.init)
    if types.contains(where: { $0.conforms(to: .fileURL) }) {
      return UTType.fileURL.identifier
    }
    return identifiers.first { identifier in
      guard let type = UTType(identifier) else { return false }
      return type.conforms(to: .data) && !type.conforms(to: .text) && !type.conforms(to: .url)
    }
  }

  /// Whether any item of a drag is a file to send.
  static func canHandle(_ drag: [[String]]) -> Bool {
    drag.contains { fileType(in: $0) != nil }
  }

  /// The drop proposal: a copy only for a file drag on an attached view.
  /// Over the bar there is no drop interaction, so the system forbids it.
  static func allowsCopy(file: Bool, attached: Bool) -> Bool {
    file && attached
  }
}
