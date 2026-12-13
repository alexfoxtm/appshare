import Foundation

/// Offline proof for the 331 control consent parser and ask composer.
/// One positive case and one failure case; no session, socket or input.
@main
struct MirrorControlConsentProbe {
  static func main() {
    positive()
    failure()
    print("CONTROL CONSENT PROBE: 1 positive and 1 failure case passed")
  }

  private static func positive() {
    let granted = #"{"version":1,"phase":"granted","request":"11111111-1111-4111-8111-111111111111"}"#
    let consent = try! JSONDecoder().decode(MirrorControlConsent.self, from: Data(granted.utf8))
    precondition(consent.version == 1 && consent.phase == .granted)
    precondition(consent.request == "11111111-1111-4111-8111-111111111111")
    precondition(
      consent.agrees(
        controlScope: "44444444-4444-4444-8444-444444444444",
        pictureScope: "55555555-5555-4555-8555-555555555555"))
    let request = MirrorViewerModeRequest.controlAsk(
      generation: "11111111-1111-4111-8111-111111111111",
      display: "22222222-2222-4222-8222-222222222222")
    let body = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! NSDictionary
    precondition(
      body == [
        "generation": "11111111-1111-4111-8111-111111111111",
        "mode": "mirror",
        "display": "22222222-2222-4222-8222-222222222222",
        "control": false,
        "mirrorControlConsent": 1,
      ])
  }

  private static func failure() {
    // An unknown member rejects the whole consent.
    let extra =
      #"{"version":1,"phase":"pending","request":"11111111-1111-4111-8111-111111111111","extra":true}"#
    precondition(
      (try? JSONDecoder().decode(MirrorControlConsent.self, from: Data(extra.utf8))) == nil)
    // Pending must not smuggle a scope, and no request may be the picture.
    let pending =
      #"{"version":1,"phase":"pending","request":"11111111-1111-4111-8111-111111111111"}"#
    let consent = try! JSONDecoder().decode(MirrorControlConsent.self, from: Data(pending.utf8))
    precondition(
      !consent.agrees(
        controlScope: "44444444-4444-4444-8444-444444444444",
        pictureScope: "55555555-5555-4555-8555-555555555555"))
    precondition(
      !consent.agrees(
        controlScope: nil, pictureScope: "11111111-1111-4111-8111-111111111111"))
  }
}
