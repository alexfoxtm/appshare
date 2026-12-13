import Foundation

@main
struct Boundary {
  static func main() {
    let m = MirrorMic.Token("11111111-1111-4111-8111-111111111111")!
    let a = MirrorMic.Token("22222222-2222-4222-8222-222222222222")!
    let end = MirrorMic.Envelope(grant: m, arm: a, inner: .end)
    let bytes = end.serialized()!
    precondition(bytes.count == MirrorMic.overheadBytes + 1)
    precondition(MirrorMic.externalCap(bytes) == bytes.count)
    precondition(MirrorMic.Envelope(bytes.dropLast()) == nil)
    precondition(MirrorMic.Envelope(bytes + Data([0])) == nil)
    let alias = (Data([12, 12]) + bytes).dropFirst(2)
    let parsed = MirrorMic.Envelope(alias) == end && MirrorMic.Envelope(bytes) == end
    let offer = MirrorMic.Envelope(grant: m, arm: a, inner: .format(MicrophoneFormat()))
    precondition(MirrorMic.Envelope(offer.serialized()!) == offer)
    print("kind 48 End length", bytes.count, "complete", parsed ? "accepted" : "rejected", "short and padded Ends rejected")
    precondition(CommandLine.arguments.count == 2)
    if parsed {
      if CommandLine.arguments[1] != "corrected" {exit(9)}
      print("PASS corrected End round trip including Data slice")
    } else {
      if CommandLine.arguments[1] != "baseline" {exit(10)}
      print("REPRODUCED baseline rejected its own exact End")
    }
  }
}
