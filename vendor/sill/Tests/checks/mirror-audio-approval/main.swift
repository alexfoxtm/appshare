import Foundation

// Synthetic identities only: stand-in connections, no sound, no display, no device.
let one = NSObject(), two = NSObject()
let recipient = ObjectIdentifier(one), stranger = ObjectIdentifier(two)
let fence = ScopedPublication()

func expect(_ ok: Bool, _ what: String) {
    if !ok { print("FAIL \(what)"); exit(1) }
}

// MARK: Legacy: a Hello capability is never the Mac's approval

// A Mirror grant that inherited `scopedAudio` from the viewer's Hello (the pre-fix production
// wiring) has appAudio true and no approved token. It must not subscribe: the Mac never asked.
let legacy = UUID(), legacyEpoch = UUID(), legacyArm = UUID()
fence.prepare(.init(generation: legacy, recipient: recipient, clipboard: false, microphone: true,
                    appAudio: true, mirrorDisplay: 2))
expect(fence.bindCapture(legacyEpoch, generation: legacy) && fence.activateCapture(legacyEpoch, generation: legacy),
       "the legacy Mirror capture binds")
expect(!fence.setListening(true, generation: legacy, subscription: legacyArm),
       "a hello capability is not Mirror sound approval")
expect(!fence.allows(.audio, to: recipient, generation: legacy), "no whole-Mac sound without the Mac's approval")
expect(fence.subscription(for: legacy) == nil, "no subscription without the Mac's approval")

// The Mac's own answer is the only arm: the approved request, and nothing else.
expect(fence.setMirrorAudio(mic: false, request: legacyArm.uuidString.lowercased(), generation: legacy,
                            epoch: legacyEpoch), "the Mac's approval arms sound on this capture")
expect(!fence.setListening(true, generation: legacy, subscription: UUID()),
       "a fresh token is not the approved arm")
expect(fence.setListening(true, generation: legacy, subscription: legacyArm), "the approved arm subscribes")
expect(fence.allows(.audio, to: recipient, generation: legacy), "approved sound goes to the recipient")
expect(!fence.allows(.audio, to: stranger, generation: legacy), "and to no one else")
expect(fence.subscription(for: legacy) == legacyArm, "the live subscription is the approved one")

// Stop: the grant's revoke fences the sound and its subscription together.
expect(fence.revoke(legacy), "Stop revokes the Mirror grant")
expect(fence.listeningNow == nil && !fence.allows(.audio, to: recipient, generation: legacy),
       "Stop clears the subscription and the sound")

// MARK: Current: approval belongs to one capture

let current = UUID(), currentEpoch = UUID(), currentArm = UUID()
fence.prepare(.init(generation: current, recipient: recipient, clipboard: false, microphone: false,
                    mirrorDisplay: 2))
expect(fence.bindCapture(currentEpoch, generation: current) && fence.activateCapture(currentEpoch, generation: current),
       "the Mirror-control capture binds")
expect(!fence.setListening(true, generation: current, subscription: currentArm),
       "Mirror-control sound waits for the Mac's answer too")
expect(!fence.setMirrorAudio(mic: false, request: currentArm.uuidString.lowercased(), generation: current,
                             epoch: UUID()), "a late answer cannot arm another capture epoch")
expect(fence.setMirrorAudio(mic: false, request: currentArm.uuidString.lowercased(), generation: current,
                            epoch: currentEpoch), "the Mac approves this capture")
expect(fence.setListening(true, generation: current, subscription: currentArm), "its approved arm listens")
expect(fence.allows(.audio, to: recipient, generation: current), "its sound is allowed")
expect(fence.setMirrorAudio(mic: false, request: nil, generation: current, epoch: currentEpoch),
       "the Mac can withdraw sound")
expect(fence.listeningNow == nil && !fence.allows(.audio, to: recipient, generation: current),
       "withdrawal ends the subscription and the sound")

// MARK: Independent window-share audio is untouched by Mirror approval

let window = UUID(), windowArm = UUID()
fence.prepare(.init(generation: window, recipient: recipient, clipboard: false, microphone: true,
                    appAudio: true))
expect(fence.activate(window), "the window grant activates")
expect(fence.setListening(true, generation: window, subscription: windowArm),
       "a window share still listens on its hello capability")
expect(fence.allows(.audio, to: recipient, generation: window), "window-share sound still flows")
expect(fence.setListening(false, generation: window, subscription: windowArm), "and still stops")
expect(!fence.allows(.audio, to: recipient, generation: window), "with no sound after the stop")

// MARK: The production wiring the pure state cannot see

let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
let squeezed = coordinator.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
expect(!squeezed.contains("appAudio: scopedAudioHellos[id] === connection"),
       "the Mirror grant never takes sound approval from the Hello")
expect(squeezed.contains("appAudio: false, mirrorDisplay: displayID)"),
       "the Mirror grant starts with sound unapproved")
expect(squeezed.contains("if session.mirrorControlConsent, let audio = mirrorAudio, audio.scope == mirror.pictureScope"),
       "Mirror sound stays behind the consent negotiation")

// MARK: The session button's exact commands ride the existing mirrorAudio control

expect(MirrorAudioRequest.Feature(rawValue: "microphone.arm") == .microphoneArm
       && MirrorAudioRequest.Feature(rawValue: "microphone.disarm") == .microphoneDisarm,
       "the session button's exact strings decode on the existing mirrorAudio control")
expect(MirrorAudioRequest.Feature(rawValue: "microphone.armed") == nil,
       "the Mac's answers are not commands")
let armScope = UUID().uuidString.lowercased(), armRequest = UUID().uuidString.lowercased()
let armPayload = Data(#"{"scope":"\#(armScope)","request":"\#(armRequest)","feature":"microphone.arm","enabled":true}"#.utf8)
expect((try? JSONDecoder().decode(MirrorAudioRequest.self, from: armPayload))?.feature == .microphoneArm,
       "an inbound arm decodes from the session's control payload")
expect(squeezed.contains("case .microphoneArm:"), "the host switches on the arm command")

// MARK: A refused arm and a failed route leave no microphone authority

let arm = UUID(), armEpoch = UUID(), micRequest = UUID().uuidString.lowercased()
fence.prepare(.init(generation: arm, recipient: recipient, clipboard: false, microphone: false,
                    mirrorDisplay: 2))
expect(fence.bindCapture(armEpoch, generation: arm) && fence.activateCapture(armEpoch, generation: arm),
       "the microphone arm's Mirror capture binds")

// A refusal before any approval.
expect(MirrorMicrophoneApproval.apply(armed: false, request: micRequest, to: fence,
                                      generation: arm, epoch: armEpoch) == nil,
       "a refused arm approves nothing")
expect(fence.grant?.microphone == false && fence.grant?.mirrorMic == nil,
       "a refused arm leaves the microphone flag false and the request empty")
expect(fence.grant?.permits(.microphone, from: recipient) == false,
       "a refused arm admits no microphone packets")

// The same refusal after an approved arm withdraws both, not one.
expect(MirrorMicrophoneApproval.apply(armed: true, request: micRequest, to: fence,
                                      generation: arm, epoch: armEpoch) == micRequest,
       "an accepted arm approves its request")
expect(fence.grant?.permits(.microphone, from: recipient) == true,
       "an accepted arm admits the microphone")
expect(MirrorMicrophoneApproval.apply(armed: false, request: micRequest, to: fence,
                                      generation: arm, epoch: armEpoch) == nil,
       "a later refusal approves nothing")
expect(fence.grant?.microphone == false && fence.grant?.mirrorMic == nil
       && fence.grant?.permits(.microphone, from: recipient) == false,
       "a later refusal leaves no microphone authority")

// A route that could not arm (unavailable or failed) withdraws the approval it was given.
expect(MirrorMicrophoneApproval.apply(armed: true, request: micRequest, to: fence,
                                      generation: arm, epoch: armEpoch) == micRequest,
       "the arm before a route failure approves")
MirrorMicrophoneApproval.withdraw(from: fence, generation: arm, epoch: armEpoch)
expect(fence.grant?.microphone == false && fence.grant?.mirrorMic == nil
       && fence.grant?.permits(.microphone, from: recipient) == false,
       "an unavailable or failed route withdraws the publication's grant")

print("Mirror sound: a hello capability is not approval; the Mac's one answer arms one arm;")
print("independent window-share sound and Stop keep their rules. Legacy clients get no Mirror sound.")
