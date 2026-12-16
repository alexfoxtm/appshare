import Foundation

/// Offline proof that a picture grant names both catalog identities. The
/// picture scope alone is not the picture: a replacement display reusing the
/// accepted scope admits nothing, and only the exact display plus scope does.
@main
struct MirrorPictureIdentityProbe {
  private static let displayA = "22222222-2222-4222-8222-222222222222"
  private static let displayB = "33333333-3333-4333-8333-333333333333"
  private static let picture = "55555555-5555-4555-8555-555555555555"
  private static let otherPicture = "66666666-6666-4666-8666-666666666666"

  private static func catalog(_ display: String, scope: String?) -> MirrorMirrorGrant {
    let picture = scope.map { #","pictureScope":"\#($0)""# } ?? ""
    let json = """
      {"displays":[{"id":"\(displayA)","name":"Built-in"},{"id":"\(displayB)","name":"External"}],
        "display":"\(display)","canControl":false\(picture)}
      """
    return try! JSONDecoder().decode(MirrorMirrorGrant.self, from: Data(json.utf8))
  }

  static func main() {
    let accepted = MirrorPictureGrantTag(
      owner: 1, generation: 2, scope: picture, display: displayA)
    let exact = catalog(displayA, scope: picture)
    precondition(exact.valid && exact.names(accepted), "Exact display and scope admitted")
    precondition(
      !catalog(displayB, scope: picture).names(accepted),
      "Same scope on another display refused")
    precondition(
      !catalog(displayA, scope: otherPicture).names(accepted),
      "Same display with another scope refused")
    precondition(
      !catalog(displayA, scope: nil).names(accepted),
      "A catalog with no picture refuses")
    precondition(
      !catalog(displayB, scope: picture).names(MirrorPictureGrantTag(owner: 1, generation: 2, scope: picture)),
      "A grant with no display is never admitted")
    print(
      "PICTURE IDENTITY PROBE: exact display+scope accepted, same scope on another display refused, passed")
  }
}
