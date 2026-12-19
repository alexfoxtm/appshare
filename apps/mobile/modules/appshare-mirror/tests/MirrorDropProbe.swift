import Foundation

// Offline probe for the pure MirrorDrop policy: which dragged items are files
// to send, and when the drop proposal is a copy. It opens no view or session:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorDrop.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorDropProbe.swift \
//     -o /tmp/MirrorDropProbe && /tmp/MirrorDropProbe

@main
private struct MirrorDropProbe {
  static func main() {
    filesAreAccepted()
    textIsNeverAFile()
    mixedDragsSendTheirFiles()
    proposalIsCopyOnlyOverThePicture()
    print("MIRROR DROP PROBE: files accepted, text refused, proposal passed")
  }

  private static func filesAreAccepted() {
    // A PDF from Files, a photo from Photos: the most specific data type.
    precondition(MirrorDrop.fileType(in: ["com.adobe.pdf", "public.data", "public.item"]) == "com.adobe.pdf")
    precondition(MirrorDrop.fileType(in: ["public.jpeg", "public.image", "public.data"]) == "public.jpeg")
    // A text file dragged from Files is still a file: its URL decides.
    precondition(
      MirrorDrop.fileType(in: ["public.plain-text", "public.text", "public.data", "public.file-url"])
        == "public.file-url")
    // A movie or an archive has no text face at all.
    precondition(MirrorDrop.fileType(in: ["public.mpeg-4", "public.movie", "public.data"]) == "public.mpeg-4")
  }

  private static func textIsNeverAFile() {
    // Notes text, rich text and a web address are not files.
    precondition(MirrorDrop.fileType(in: ["public.utf8-plain-text", "public.plain-text", "public.text"]) == nil)
    precondition(MirrorDrop.fileType(in: ["public.rtf", "public.text"]) == nil)
    precondition(MirrorDrop.fileType(in: ["public.url", "public.text"]) == nil)
    precondition(!MirrorDrop.canHandle([["public.utf8-plain-text", "public.plain-text"]]))
    // An unknown identifier is never a file.
    precondition(MirrorDrop.fileType(in: ["dev.example.unknown"]) == nil)
  }

  private static func mixedDragsSendTheirFiles() {
    let text = ["public.utf8-plain-text", "public.plain-text"]
    let pdf = ["com.adobe.pdf", "public.data"]
    precondition(!MirrorDrop.canHandle([text]))
    precondition(MirrorDrop.canHandle([text, pdf]))
    precondition(!MirrorDrop.canHandle([]))
  }

  private static func proposalIsCopyOnlyOverThePicture() {
    precondition(MirrorDrop.allowsCopy(file: true, attached: true))
    // A file drag on a detached view, and any drag without a file, is refused.
    precondition(!MirrorDrop.allowsCopy(file: true, attached: false))
    precondition(!MirrorDrop.allowsCopy(file: false, attached: true))
  }
}
