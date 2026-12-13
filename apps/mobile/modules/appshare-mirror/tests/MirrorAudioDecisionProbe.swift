import Foundation

/// Offline proof for the sound and microphone viewer decision layer.
/// One positive scenario and one failure scenario; no session, socket,
/// permission prompt, audio unit, capture, UI or wire bytes.
@main
struct MirrorAudioDecisionProbe {
  private static let focus = "11111111-1111-4111-8111-111111111111"
  private static let display = "22222222-2222-4222-8222-222222222222"
  private static let picture = "33333333-3333-4333-8333-333333333333"
  private static let sound1 = "44444444-4444-4444-8444-444444444444"
  private static let sound2 = "55555555-5555-4555-8555-555555555555"
  private static let sound3 = "56565656-5656-4565-8565-565656565656"
  private static let subscription1 = "66666666-6666-4666-8666-666666666666"
  private static let subscription2 = "77777777-7777-4777-8777-777777777777"
  private static let subscription3 = "78787878-7878-4787-8787-787878787878"
  private static let subscription4 = "79797979-7979-4797-8797-797979797979"
  private static let mic1 = "88888888-8888-4888-8888-888888888888"
  private static let mic2 = "99999999-9999-4999-8999-999999999999"
  private static let mic3 = "99999999-9999-4999-8999-999999999993"
  private static let mic4 = "99999999-9999-4999-8999-999999999994"
  private static let mic5 = "99999999-9999-4999-8999-999999999995"
  private static let mic6 = "99999999-9999-4999-8999-999999999996"
  private static let mic7 = "99999999-9999-4999-8999-999999999997"
  private static let arm1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
  private static let arm2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
  private static let arm3 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  private static let arm4 = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
  private static let arm5 = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
  private static let arm6 = "12121212-1212-4212-8212-121212121212"
  private static let arm7 = "16161616-1616-4616-8616-161616161616"
  private static let arm8 = "17171717-1717-4717-8717-171717171717"
  private static let arm9 = "18181818-1818-4818-8818-181818181818"
  private static let launch = "ffffffff-ffff-4fff-8fff-ffffffffffff"
  private static let revision1 = "revision-1"
  private static let revision2 = "revision-2"

  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  static func main() {
    positive()
    failure()
    print("AUDIO DECISION PROBE: 1 positive and 1 failure case passed (\(assertions) checks)")
  }

  private static func makeOwner(epoch: Int = 1) -> MirrorAudioOwner {
    MirrorAudioOwner(
      epoch: epoch, focusId: focus, display: display,
      picture: MirrorPictureGrantTag(
        owner: epoch, generation: 2, scope: picture, request: nil, windowId: nil))
  }

  private static func soundGrant(_ token: String, owner: MirrorAudioOwner) -> MirrorSoundGrant {
    MirrorSoundGrant(token: token, display: owner.display, picture: owner.picture)
  }

  private static func micGrant(_ token: String, owner: MirrorAudioOwner) -> MirrorMicGrant {
    MirrorMicGrant(
      token: token, display: owner.display, picture: owner.picture,
      recipient: MirrorMicRecipient(
        name: "Receiver", bundleID: "com.example.receiver", launchID: launch, pid: 4242))
  }

  private static func positive() {
    var decision = MirrorAudioDecision()
    let owner = makeOwner()
    let sound = soundGrant(sound1, owner: owner)
    let mic = micGrant(mic1, owner: owner)

    // A tap is never current before the host observation.
    let early = decision.shareMicrophone(
      owner: owner, foreground: true, grant: mic, permission: .granted,
      availability: .available, arm: arm1, revision: revision1)
    check(early.mic.isEmpty, "A tap before any observation arms nothing")

    let observed = decision.reconcile(
      owner: owner, foreground: true, soundGrant: sound, micGrant: mic)
    check(observed.sound.isEmpty && observed.mic.isEmpty, "An idle observation has no effects")

    let listen = decision.listen(
      owner: owner, foreground: true, grant: sound, subscription: subscription1)
    check(
      listen.sound == [.beginPlayback(grant: sound1, subscription: subscription1)],
      "Listen starts playback under the exact grant")
    check(listen.mic.isEmpty && decision.mic.phase == .off, "Sound never arms the microphone")

    let tap = decision.shareMicrophone(
      owner: owner, foreground: true, grant: mic, permission: .undetermined,
      availability: .available, arm: arm1, revision: revision1)
    check(tap.mic == [.requestPermission(arm: arm1)], "The explicit tap asks for permission once")

    let pendingUndetermined = decision.microphonePermissionChanged(.undetermined)
    check(
      pendingUndetermined.mic.isEmpty && decision.mic.phase != .off,
      "An undetermined change never cancels the open prompt")

    let resolved = decision.microphonePermissionResolved(
      .granted, owner: owner, foreground: true, grant: mic, availability: .available,
      arm: arm1, revision: revision1)
    check(
      resolved.mic == [.sendOffer(grant: mic1, arm: arm1)],
      "A live press sends the offer without a codec")

    let waiting = decision.microphoneState(
      MirrorMicState(inUse: false, grant: mic1, arm: arm1), owner: owner)
    check(waiting.mic.isEmpty, "An idle state does not open capture")

    let demand = decision.microphoneState(
      MirrorMicState(inUse: true, grant: mic1, arm: arm1), owner: owner)
    check(
      demand.mic == [.beginCapture(grant: mic1, arm: arm1)],
      "Capture opens only after the matching inUse")
    check(
      decision.sound.phase
        == .listening(owner: owner, grant: sound, subscription: subscription1),
      "Microphone demand leaves sound listening")

    let foreign = decision.microphoneState(
      MirrorMicState(inUse: false, grant: mic2, arm: arm2), owner: owner)
    check(foreign.mic.isEmpty, "A foreign kind 16 tuple cannot end the armed capture")
    let lostDemand = decision.microphoneState(
      MirrorMicState(inUse: false, grant: nil, arm: nil), owner: owner)
    check(
      lostDemand.mic == [.endCapture(grant: mic1, arm: arm1), .sendEnd(grant: mic1, arm: arm1)],
      "The Mac's empty demand tuple ends capture and sends End at once")
    check(decision.mic.phase == .off, "Demand loss leaves the microphone off")

    let stopSound = decision.stopSound(owner: owner, subscription: subscription1)
    check(
      stopSound.sound == [.endPlayback(grant: sound1, subscription: subscription1)],
      "Stop sound ends only sound")

    // A local Stop keeps G current: a fresh subscription may Listen again.
    let relisten = decision.listen(
      owner: owner, foreground: true, grant: sound, subscription: subscription2)
    check(
      relisten.sound == [.beginPlayback(grant: sound1, subscription: subscription2)],
      "A local Stop allows a fresh Listen under the still-current grant")
    let retainedSoundStop = decision.stopSound(owner: owner, subscription: subscription1)
    check(
      retainedSoundStop.sound.isEmpty
        && decision.sound.phase
          == .listening(owner: owner, grant: sound, subscription: subscription2),
      "A retained Stop spares the listening replacement")

    // A host replacement of M retires the old grant and names the new one.
    let replacementMic = micGrant(mic2, owner: owner)
    _ = decision.reconcile(
      owner: owner, foreground: true, soundGrant: sound, micGrant: replacementMic)
    let replacementShare = decision.shareMicrophone(
      owner: owner, foreground: true, grant: replacementMic, permission: .granted,
      availability: .available, arm: arm2, revision: revision2)
    check(
      replacementShare.mic == [.sendOffer(grant: mic2, arm: arm2)],
      "A new tap offers the replacement arm")
    let retainedMicStop = decision.stopMicrophone(owner: owner, arm: arm1)
    check(
      retainedMicStop.mic.isEmpty
        && decision.mic.phase
          == .armed(owner: owner, grant: replacementMic, arm: arm2, demand: false),
      "A retained Stop spares the offered replacement")

    let liveSoundStop = decision.stopSound(owner: owner, subscription: subscription2)
    check(
      liveSoundStop.sound == [.endPlayback(grant: sound1, subscription: subscription2)],
      "The current subscription still stops")
    let liveMicStop = decision.stopMicrophone(owner: owner, arm: arm2)
    check(
      liveMicStop.mic == [.sendEnd(grant: mic2, arm: arm2)],
      "The current arm still stops")
    check(decision.mic.phase == .off && decision.sound.phase == .off, "The replacements end off")
  }

  private static func failure() {
    var decision = MirrorAudioDecision()
    let first = makeOwner(epoch: 1)
    let second = makeOwner(epoch: 2)

    let windowOwner = MirrorAudioOwner(
      epoch: 1, focusId: focus, display: display,
      picture: MirrorPictureGrantTag(
        owner: 1, generation: 3, scope: picture, request: nil, windowId: 7))
    _ = decision.reconcile(
      owner: windowOwner, foreground: true, soundGrant: soundGrant(sound1, owner: windowOwner),
      micGrant: nil)
    let windowListen = decision.listen(
      owner: windowOwner, foreground: true, grant: soundGrant(sound1, owner: windowOwner),
      subscription: subscription1)
    check(windowListen.sound.isEmpty, "A window share is never a media owner")

    _ = decision.reconcile(
      owner: first, foreground: true, soundGrant: soundGrant(sound1, owner: first), micGrant: nil)
    _ = decision.listen(
      owner: first, foreground: true, grant: soundGrant(sound1, owner: first),
      subscription: subscription1)
    let replaced = decision.reconcile(
      owner: second, foreground: true, soundGrant: soundGrant(sound2, owner: second),
      micGrant: nil)
    check(
      replaced.sound == [.endPlayback(grant: sound1, subscription: subscription1)],
      "A replacement owner stops the old playback")
    let delayedTap = decision.listen(
      owner: first, foreground: true, grant: soundGrant(sound1, owner: first),
      subscription: subscription2)
    check(delayedTap.sound.isEmpty, "A delayed tap never binds a replaced owner")
    let resurrected = decision.listen(
      owner: second, foreground: true, grant: soundGrant(sound2, owner: second),
      subscription: subscription1)
    check(resurrected.sound.isEmpty, "An old subscription is never resurrected")

    var bounded = MirrorAudioDecision()
    for counter in 1...1026 {
      let value = String(format: "99999999-1111-4111-8111-%012d", counter)
      _ = bounded.reconcile(owner: second, foreground: true,
                            soundGrant: soundGrant(value, owner: second), micGrant: nil)
    }
    let oldest = soundGrant("99999999-1111-4111-8111-000000000001", owner: second)
    _ = bounded.reconcile(owner: second, foreground: true, soundGrant: oldest, micGrant: nil)
    check(bounded.listen(owner: second, foreground: true, grant: oldest, subscription: subscription2)
      .sound.isEmpty, "Filling the history cannot restore a retired sound grant")

    let mic = micGrant(mic1, owner: second)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: soundGrant(sound2, owner: second),
      micGrant: mic)
    _ = decision.shareMicrophone(
      owner: second, foreground: true, grant: mic, permission: .granted,
      availability: .available, arm: arm1, revision: revision1)
    check(
      decision.mic.phase == .armed(owner: second, grant: mic, arm: arm1, demand: false),
      "A granted tap offers the arm")
    _ = decision.stopMicrophone(owner: second, arm: arm1)
    let reusedArm = decision.shareMicrophone(
      owner: second, foreground: true, grant: mic, permission: .granted,
      availability: .available, arm: arm1, revision: revision2)
    check(reusedArm.mic.isEmpty, "An arm is never reused")
    let recycled = decision.shareMicrophone(
      owner: second, foreground: true, grant: mic, permission: .granted,
      availability: .available, arm: arm2, revision: revision2)
    check(recycled.mic.isEmpty, "A spent microphone grant cannot authorize a new arm")

    let secondMic = micGrant(mic2, owner: second)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: soundGrant(sound2, owner: second),
      micGrant: secondMic)
    _ = decision.shareMicrophone(
      owner: second, foreground: true, grant: secondMic, permission: .granted,
      availability: .available, arm: arm2, revision: revision2)
    let retired = decision.reconcile(
      owner: first, foreground: true, soundGrant: nil, micGrant: nil)
    check(
      retired.mic == [.sendEnd(grant: mic2, arm: arm2)],
      "A stale owner ends the offered arm")
    let lateDemand = decision.microphoneState(
      MirrorMicState(inUse: true, grant: mic2, arm: arm2), owner: second)
    check(lateDemand.mic.isEmpty, "A late inUse never arms a replacement")

    let awaitingGrant = micGrant(mic3, owner: first)
    _ = decision.reconcile(
      owner: first, foreground: true, soundGrant: nil, micGrant: awaitingGrant)
    let awaiting = decision.shareMicrophone(
      owner: first, foreground: true, grant: awaitingGrant, permission: .undetermined,
      availability: .available, arm: arm3, revision: revision1)
    check(awaiting.mic == [.requestPermission(arm: arm3)], "A new press owns its prompt")
    let retainedPressStop = decision.stopMicrophone(owner: first, arm: arm1)
    check(
      retainedPressStop.mic.isEmpty && decision.mic.phase != .off,
      "A retained Stop cannot cancel a successor press")
    let wrongPress = decision.microphonePermissionResolved(
      .granted, owner: first, foreground: true, grant: awaitingGrant,
      availability: .available, arm: arm1, revision: revision1)
    check(
      wrongPress.mic.isEmpty && decision.mic.phase != .off,
      "An earlier answer can neither grant nor cancel a successor")
    let latePermission = decision.microphonePermissionResolved(
      .granted, owner: second, foreground: true, grant: micGrant(mic3, owner: second),
      availability: .available, arm: arm3, revision: revision1)
    check(
      latePermission.mic.isEmpty && decision.mic.phase == .off,
      "A permission answer after a replacement arms nothing")

    let busyGrant = micGrant("14141414-1414-4414-8414-141414141414", owner: second)
    let busyArm = "15151515-1515-4515-8515-151515151515"
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: nil, micGrant: busyGrant)
    _ = decision.shareMicrophone(
      owner: second, foreground: true, grant: busyGrant, permission: .undetermined,
      availability: .available, arm: busyArm, revision: revision2)
    let busyAnswer = decision.microphonePermissionResolved(
      .granted, owner: second, foreground: true, grant: busyGrant,
      availability: .busy, arm: busyArm, revision: revision2)
    check(busyAnswer.mic.isEmpty, "A busy answer sends nothing")
    check(decision.mic.phase == .off, "A busy answer consumes the press and never rearms")
    let busyDemand = decision.microphoneState(
      MirrorMicState(inUse: true, grant: busyGrant.token, arm: busyArm), owner: second)
    check(busyDemand.mic.isEmpty, "A busy answer cannot be armed by a late inUse")

    let changedGrant = micGrant(mic4, owner: second)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: nil, micGrant: changedGrant)
    _ = decision.shareMicrophone(
      owner: second, foreground: true, grant: changedGrant, permission: .granted,
      availability: .available, arm: arm4, revision: revision1)
    let lostPermission = decision.microphonePermissionChanged(.denied)
    check(
      lostPermission.mic == [.sendEnd(grant: mic4, arm: arm4)],
      "A lost permission ends the offered arm")

    let deniedGrant = micGrant(mic5, owner: second)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: nil, micGrant: deniedGrant)
    let denied = decision.shareMicrophone(
      owner: second, foreground: true, grant: deniedGrant, permission: .denied,
      availability: .available, arm: arm6, revision: revision1)
    check(denied.mic.isEmpty, "A denied permission sends nothing")

    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: soundGrant(sound3, owner: second),
      micGrant: deniedGrant)
    _ = decision.listen(
      owner: second, foreground: true, grant: soundGrant(sound3, owner: second),
      subscription: subscription2)
    _ = decision.shareMicrophone(
      owner: second, foreground: true, grant: deniedGrant, permission: .granted,
      availability: .available, arm: arm5, revision: revision1)
    let interrupted = decision.interrupted()
    check(
      interrupted.sound == [.endPlayback(grant: sound3, subscription: subscription2)],
      "Interruption stops sound")
    check(
      interrupted.mic == [.sendEnd(grant: mic5, arm: arm5)],
      "Interruption ends the offered arm")
    check(
      decision.sound.phase == .off && decision.mic.phase == .off,
      "Interruption leaves both off")
    let afterInterruption = decision.listen(
      owner: second, foreground: true, grant: soundGrant(sound3, owner: second),
      subscription: subscription3)
    check(afterInterruption.sound.isEmpty, "An interrupted observation is never reused")
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: soundGrant(sound3, owner: second),
      micGrant: nil)
    let freshObservation = decision.listen(
      owner: second, foreground: true, grant: soundGrant(sound3, owner: second),
      subscription: subscription3)
    check(
      freshObservation.sound == [.beginPlayback(grant: sound3, subscription: subscription3)],
      "A fresh observation allows a fresh Listen")
    _ = decision.stopSound(owner: second, subscription: subscription3)

    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: soundGrant(sound2, owner: second),
      micGrant: nil)
    let replayedSound = decision.listen(
      owner: second, foreground: true, grant: soundGrant(sound2, owner: second),
      subscription: subscription4)
    check(replayedSound.sound.isEmpty, "A withdrawn sound grant is never current again")

    let retryGrant = micGrant(mic6, owner: second)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: nil, micGrant: retryGrant)
    let prompt = decision.shareMicrophone(
      owner: second, foreground: true, grant: retryGrant, permission: .undetermined,
      availability: .available, arm: arm7, revision: revision1)
    check(prompt.mic == [.requestPermission(arm: arm7)], "A fresh grant can ask for permission")
    var promptLoss = decision
    _ = promptLoss.reconcile(owner: nil, foreground: false, soundGrant: nil, micGrant: nil)
    _ = promptLoss.reconcile(owner: second, foreground: true, soundGrant: nil, micGrant: retryGrant)
    check(promptLoss.microphonePermissionResolved(
      .granted, owner: second, foreground: true, grant: retryGrant, availability: .available,
      arm: arm7, revision: revision1).mic.isEmpty, "A permission callback cannot survive focus loss")
    check(promptLoss.shareMicrophone(
      owner: second, foreground: true, grant: retryGrant, permission: .granted, availability: .available,
      arm: arm8, revision: revision2).mic == [.sendOffer(grant: mic6, arm: arm8)],
      "A new tap can use an unspent offer after the permission sheet loses focus")
    _ = decision.stopMicrophone(owner: second, arm: arm7)
    let reusedPromptArm = decision.shareMicrophone(
      owner: second, foreground: true, grant: retryGrant, permission: .granted,
      availability: .available, arm: arm7, revision: revision2)
    check(
      reusedPromptArm.mic.isEmpty,
      "A prompted arm stays burned after a pre-offer cancellation")
    let retry = decision.shareMicrophone(
      owner: second, foreground: true, grant: retryGrant, permission: .granted,
      availability: .available, arm: arm8, revision: revision2)
    check(
      retry.mic == [.sendOffer(grant: mic6, arm: arm8)],
      "A never-offered grant allows a fresh tap after a pre-offer cancellation")
    _ = decision.stopMicrophone(owner: second, arm: arm8)
    let offeredAgain = decision.shareMicrophone(
      owner: second, foreground: true, grant: retryGrant, permission: .granted,
      availability: .available, arm: arm9, revision: revision2)
    check(offeredAgain.mic.isEmpty, "An offered grant is never tapped again")

    let withdrawnGrant = micGrant(mic7, owner: second)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: nil, micGrant: withdrawnGrant)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: nil, micGrant: nil)
    _ = decision.reconcile(
      owner: second, foreground: true, soundGrant: nil, micGrant: withdrawnGrant)
    let replayedMic = decision.shareMicrophone(
      owner: second, foreground: true, grant: withdrawnGrant, permission: .granted,
      availability: .available, arm: arm9, revision: revision2)
    check(replayedMic.mic.isEmpty, "A withdrawn microphone grant is never current again")

    check(
      MirrorMicRecipient(name: "", bundleID: "com.example.receiver", launchID: launch, pid: 7)
        .isValid == false,
      "An unnamed receiving app is never valid")
    check(
      MirrorMicRecipient(name: "Receiver", bundleID: "", launchID: launch, pid: 7)
        .isValid == false,
      "A receiving app without a bundle is never valid")
    check(
      MirrorMicRecipient(
        name: "Receiver", bundleID: "com.example.receiver", launchID: launch, pid: 0
      ).isValid == false,
      "A receiving app without a process is never valid")
    check(
      MirrorMicRecipient(
        name: "Receiver", bundleID: "com.example.receiver", launchID: "not-a-launch", pid: 7
      ).isValid == false,
      "A receiving app needs the Mac's canonical launch stamp")
    check(
      MirrorMicRecipient(name: "Receiver", bundleID: "com.example.receiver", launchID: launch, pid: 7)
        .isValid,
      "A named app instance with a launch stamp and pid is valid")
  }
}
