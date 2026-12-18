import Foundation

// Synthetic identities only: two stand-in connections, no sound, no device.
let one = NSObject(), two = NSObject()
let recipient = ObjectIdentifier(one), stranger = ObjectIdentifier(two)
let fence = ScopedPublication()

// Capability: only `scopedAudio` 1 with AAC-ELD. Old viewers (no field) and odd codec lists stay silent.
precondition(ScopedPublication.playsAudio(scopedAudio: 1, codecs: ["aac-eld"]))
precondition(!ScopedPublication.playsAudio(scopedAudio: nil, codecs: ["aac-eld"]))
precondition(!ScopedPublication.playsAudio(scopedAudio: 0, codecs: ["aac-eld"]))
precondition(!ScopedPublication.playsAudio(scopedAudio: 1, codecs: nil))
precondition(!ScopedPublication.playsAudio(scopedAudio: 1, codecs: ["pcm"]))

// A view-only grant: no sound, no listen accepted, kind 204 not permitted.
let viewOnly = UUID()
fence.prepare(.init(generation: viewOnly, recipient: recipient, clipboard: false, microphone: false))
precondition(fence.activate(viewOnly))
precondition(!fence.grant!.permits(.scopedAudioListen, from: recipient))
precondition(!fence.setListening(true, generation: viewOnly, subscription: UUID()))
precondition(!fence.allows(.audio, to: recipient, generation: viewOnly) && fence.subscription(for: viewOnly) == nil)
precondition(fence.revoke(viewOnly))

// A grant with the app's sound: nothing before listen, nothing while pending, only its recipient.
let a = UUID(), arm1 = UUID(), arm2 = UUID()
fence.prepare(.init(generation: a, recipient: recipient, clipboard: false, microphone: true, appAudio: true))
precondition(!fence.setListening(true, generation: a, subscription: arm1))   // pending: not live yet
precondition(fence.activate(a))
precondition(fence.grant!.permits(.scopedAudioListen, from: recipient) && !fence.grant!.permits(.scopedAudioListen, from: stranger))
precondition(!fence.allows(.audio, to: recipient, generation: a))           // granted, not listening
precondition(fence.setListening(true, generation: a, subscription: arm1))
precondition(!fence.setListening(true, generation: a, subscription: arm1))  // a repeat changes nothing
precondition(fence.subscription(for: a) == arm1 && fence.listeningNow?.subscription == arm1)
precondition(fence.allows(.audio, to: recipient, generation: a))
precondition(!fence.allows(.audio, to: stranger, generation: a))            // recipient isolation
precondition(!fence.allows(.audio, to: recipient))                          // no generation, no sound
precondition(!fence.allows(.audio, to: recipient, generation: UUID()))

// Withdraw needs the current subscription; a re-arm needs a new one, and the old stamp is then stale.
precondition(!fence.setListening(false, generation: a, subscription: arm2))
precondition(fence.setListening(false, generation: a, subscription: arm1))
precondition(!fence.allows(.audio, to: recipient, generation: a) && fence.subscription(for: a) == nil)
precondition(fence.setListening(true, generation: a, subscription: arm2))
precondition(fence.subscription(for: a) == arm2 && fence.subscription(for: a) != arm1)

// The pipeline's key: another arm or another grant of the same app is another source (a new epoch).
let keyArm1 = AudioKey.scopedApp(pid: 501, display: 1, name: "Fixture", grant: a, subscription: arm1)
let keyArm2 = AudioKey.scopedApp(pid: 501, display: 1, name: "Fixture", grant: a, subscription: arm2)
precondition(keyArm1 != keyArm2 && keyArm1 == AudioKey.scopedApp(pid: 501, display: 1, name: "Renamed", grant: a, subscription: arm1))
precondition(keyArm1 != AudioKey.scopedApp(pid: 501, display: 1, name: "Fixture", grant: UUID(), subscription: arm1))
precondition(keyArm1 != AudioKey.scopedApp(pid: 502, display: 1, name: "Fixture", grant: a, subscription: arm1))
precondition(keyArm1 != AudioKey.scopedApp(pid: 501, display: 2, name: "Fixture", grant: a, subscription: arm1))
precondition(keyArm1 != AudioKey.app(pid: 501, display: 1, name: "Fixture") && keyArm1 != .desktop)
precondition(AudioSourceRule.decide(current: keyArm1, phase: .running, lastStartAt: 0, wanted: keyArm2, now: 1) == .start)
precondition(AudioSourceRule.decide(current: keyArm1, phase: .running, lastStartAt: 0, wanted: keyArm1, now: 1) == .keep)

// Stop (revoke): everything of grant a is fenced, and its listen does not carry to grant b.
precondition(fence.revoke(a))
precondition(!fence.allows(.audio, to: recipient, generation: a) && fence.listeningNow == nil)
let b = UUID()
fence.prepare(.init(generation: b, recipient: recipient, clipboard: false, microphone: true, appAudio: true))
precondition(fence.activate(b))
precondition(!fence.allows(.audio, to: recipient, generation: b) && !fence.allows(.audio, to: recipient, generation: a))
precondition(!fence.setListening(true, generation: a, subscription: UUID()))   // an answer to the earlier grant
precondition(!fence.allows(.audio, to: recipient, generation: b))

// Switch to another recipient: the old one hears nothing, even with its old token.
precondition(fence.setListening(true, generation: b, subscription: UUID()))
let c = UUID(), armC = UUID()
fence.prepare(.init(generation: c, recipient: stranger, clipboard: false, microphone: false, appAudio: true))
precondition(fence.activate(c))
precondition(!fence.allows(.audio, to: recipient, generation: b) && !fence.allows(.audio, to: stranger, generation: c))
precondition(fence.setListening(true, generation: c, subscription: armC))
precondition(fence.allows(.audio, to: stranger, generation: c) && !fence.allows(.audio, to: recipient, generation: c))
fence.revokeCurrent()
precondition(!fence.allows(.audio, to: stranger, generation: c) && fence.listeningNow == nil)

// The wire: kind 204's number, its JSON, the format's grant and subscription, and an old format decoding.
precondition(StreamMessageKind.scopedAudioListen.rawValue == 204 && StreamMessageKind(rawValue: 44) == .keyframeRequest)
let listen = ScopedAudioListen(grant: c.uuidString.lowercased(), listen: true, subscription: armC.uuidString.lowercased())
let json = try! JSONEncoder().encode(listen)
precondition(try! JSONDecoder().decode(ScopedAudioListen.self, from: json) == listen && json.count <= ScopedAudioListen.maxPayloadBytes)
precondition((try? JSONDecoder().decode(ScopedAudioListen.self, from: Data("{\"grant\":\"x\",\"listen\":true}".utf8))) == nil)
var format = AudioFormat(codec: AudioCodec.aacELD, sampleRate: 48_000, channels: 2, framesPerPacket: 480, epoch: 7,
                         source: AudioFormat.sourceApp, app: "Fixture")
format.grant = c.uuidString.lowercased()
format.subscription = armC.uuidString.lowercased()
let formatJSON = try! JSONEncoder().encode(format)
let formatText = String(decoding: formatJSON, as: UTF8.self)
precondition(formatText.contains("\"grant\":\"\(format.grant!)\"") &&
             formatText.contains("\"subscription\":\"\(format.subscription!)\""))
let back = try! JSONDecoder().decode(AudioFormat.self, from: formatJSON)
precondition(back.grant == format.grant && back.subscription == format.subscription && back.epoch == 7)
let old = try! JSONDecoder().decode(AudioFormat.self, from: Data("{}".utf8))
precondition(old.grant == nil && old.subscription == nil)
precondition(AudioFormat.scopedGeneration == 1 && AudioCodec.hostMakes == ["aac-eld"])   // the pure rule's literals
var list = WindowList(macName: "Fixture Mac", windows: [], active: .none)
list.scopedAudio = c.uuidString.lowercased()
precondition(try! JSONDecoder().decode(WindowList.self, from: try! JSONEncoder().encode(list)).scopedAudio == list.scopedAudio)
var hello = Hello(audio: AudioCodec.devicePlays)
precondition(!ScopedPublication.playsAudio(scopedAudio: hello.scopedAudio, codecs: hello.audio))   // an old viewer
hello.scopedAudio = AudioFormat.scopedGeneration
let helloBack = try! JSONDecoder().decode(Hello.self, from: try! JSONEncoder().encode(hello))
precondition(ScopedPublication.playsAudio(scopedAudio: helloBack.scopedAudio, codecs: helloBack.audio))
print("Scoped app sound holds: capability, consent, listen per grant and arm, recipient isolation, Stop, switch and the wire.")

// Primary Mirror audio approval belongs to one capture, independently of its control scope.
let mirror = UUID(), epoch = UUID(), request = arm1.uuidString.lowercased()
fence.prepare(.init(generation: mirror, recipient: recipient, clipboard: false, microphone: false, mirrorDisplay: 2))
precondition(fence.bindCapture(epoch, generation: mirror))
precondition(!fence.setMirrorAudio(mic: true, request: request, generation: mirror, epoch: epoch)) // not live yet
precondition(fence.activateCapture(epoch, generation: mirror))
precondition(!fence.grant!.permits(.scopedAudioListen, from: recipient))  // no sound approved yet
precondition(!fence.setListening(true, generation: mirror, subscription: arm1))
precondition(!fence.setMirrorAudio(mic: true, request: request, generation: mirror, epoch: UUID()))
precondition(fence.grant?.permits(.microphone, from: recipient) == false)
precondition(fence.setMirrorAudio(mic: false, request: request, generation: mirror, epoch: epoch))
precondition(fence.grant?.permits(.scopedAudioListen, from: recipient) == true)
precondition(!fence.allows(.audio, to: recipient, generation: mirror))    // approved sound, not listening
precondition(!fence.setListening(true, generation: mirror, subscription: arm2))
precondition(fence.setListening(true, generation: mirror, subscription: arm1))
precondition(fence.setMirrorAudio(mic: true, request: arm2.uuidString.lowercased(), generation: mirror, epoch: epoch))
precondition(fence.grant?.permits(.microphone, from: recipient) == true && fence.grant?.permits(.microphone, from: stranger) == false)
precondition(fence.setMirrorAudio(mic: true, request: nil, generation: mirror, epoch: epoch))
precondition(fence.grant?.permits(.microphone, from: recipient) == false && fence.allows(.audio, to: recipient, generation: mirror))
precondition(fence.setMirrorAudio(mic: false, request: nil, generation: mirror, epoch: epoch))
precondition(fence.listeningNow == nil && fence.grant?.appAudio == false && !fence.allows(.audio, to: recipient, generation: mirror))
precondition(fence.allowsMirror(display: 2, generation: mirror, epoch: epoch, to: recipient))
print("Mirror sound and microphone grants stay independent and end without ending the picture.")

// A Mirror audio answer touches only its own approved capture, never an ordinary grant or an unapproved arm.
let ordinary = ScopedPublication(), ordinaryGrant = UUID(), ordinaryEpoch = UUID()
ordinary.prepare(.init(generation: ordinaryGrant, recipient: recipient, clipboard: false, microphone: false))
precondition(ordinary.bindCapture(ordinaryEpoch, generation: ordinaryGrant) &&
             ordinary.activateCapture(ordinaryEpoch, generation: ordinaryGrant))
precondition(!ordinary.setMirrorAudio(mic: true, request: request, generation: ordinaryGrant, epoch: ordinaryEpoch))

let soundless = ScopedPublication(), soundlessGrant = UUID(), soundlessEpoch = UUID()
soundless.prepare(.init(generation: soundlessGrant, recipient: recipient, clipboard: false, microphone: false, appAudio: true, mirrorDisplay: 2))
precondition(soundless.bindCapture(soundlessEpoch, generation: soundlessGrant) &&
             soundless.activateCapture(soundlessEpoch, generation: soundlessGrant))
precondition(!soundless.setListening(true, generation: soundlessGrant, subscription: arm1))

let armless = ScopedPublication(), armlessGrant = UUID(), armlessEpoch = UUID()
armless.prepare(.init(generation: armlessGrant, recipient: recipient, clipboard: false, microphone: true, mirrorDisplay: 2))
precondition(armless.bindCapture(armlessEpoch, generation: armlessGrant) &&
             armless.activateCapture(armlessEpoch, generation: armlessGrant))
precondition(!armless.grant!.permits(.microphone, from: recipient))

// Full Stop is different from Stop Control. The AX restore may block or submit an asynchronous move.
let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
let start = coordinator.range(of: "private func stopMirror(for ")!.lowerBound
let end = coordinator[start...].range(of: "\n    }")!.lowerBound
let stop = coordinator[start..<end]
guard stop.contains("defer { restoreDesktop(for: id, retiring: matched) }"),
      stop.contains("retireMirrorControl(capture: mirror, keepDesktop: true)"),
      !stop.contains("matched?.stop()"),
      let revoke = stop.range(of: "publication.revoke(mirror.generation)"),
      let clear = stop.range(of: "clearMirrorMic(mirror.recipient)"),
      let dismiss = stop.range(of: "mirrorAudioPrompt?.resolve(false)"),
      revoke.upperBound <= clear.lowerBound, clear.upperBound <= dismiss.lowerBound else {
    print("FAIL Full Mirror Stop must fence media and mic before dismissal and defer display retirement.")
    exit(1)
}
precondition(fence.setMirrorInput(true, generation: mirror, epoch: epoch))
precondition(fence.mirrorInputScope(for: recipient, generation: mirror) != nil)
precondition(fence.setMirrorAudio(mic: false, request: request, generation: mirror, epoch: epoch))
precondition(fence.setListening(true, generation: mirror, subscription: arm1))
precondition(fence.setMirrorAudio(mic: true, request: request, generation: mirror, epoch: epoch))
precondition(fence.revoke(mirror))
precondition(!fence.allowsMirror(display: 2, generation: mirror, epoch: epoch, to: recipient))
precondition(fence.mirrorInputScope(for: recipient, generation: mirror) == nil)
precondition(!fence.allows(.audio, to: recipient, generation: mirror) && fence.listeningNow == nil && fence.grant == nil)

// A delayed answer on the same connection cannot approve either feature or retire the new picture.
let replacement = UUID(), replacementEpoch = UUID()
fence.prepare(.init(generation: replacement, recipient: recipient, clipboard: false, microphone: false, mirrorDisplay: 2))
precondition(fence.bindCapture(replacementEpoch, generation: replacement) &&
             fence.activateCapture(replacementEpoch, generation: replacement))
for mic in [false, true] {
    precondition(!fence.setMirrorAudio(mic: mic, request: request, generation: mirror, epoch: epoch))
}
precondition(!fence.setMirrorAudio(mic: true, request: request, generation: mirror, epoch: replacementEpoch)) // old grant, current capture
precondition(!fence.revoke(mirror) && fence.grant?.microphone == false && fence.grant?.appAudio == false)
precondition(fence.allowsMirror(display: 2, generation: replacement, epoch: replacementEpoch, to: recipient))
print("Full Mirror Stop fences picture, input, audio and mic. Late answers leave the replacement alone.")
