import Foundation

// This is an in-memory exercise of the consent logic. Lines and tokens below are test
// orchestration only. The actual Mac message types handle Listen, state, Offer and End.
func emit(_ fields: String...) {
  print(fields.joined(separator: " "))
  fflush(stdout)
}
func take(_ type: String, _ length: Int) -> [String] {
  let parts = readLine()!.split(separator: " ").map(String.init)
  precondition(parts.count == length && parts[0] == type)
  return parts
}
func roundTrip(_ value: MirrorMic.Envelope) -> MirrorMic.Envelope {
  let bytes = value.serialized()!
  precondition(bytes.count <= MirrorMic.externalCap(bytes)!)
  let decoded = MirrorMic.Envelope(bytes)!
  precondition(decoded == value)
  return decoded
}
func sendState(_ result: [MirrorMicHandler.Effect], _ active: Bool) throws {
  let states = result.compactMap { effect -> MicrophoneState? in
    guard case let .microphone(s) = effect else {return nil}
    return s
  }
  precondition(states.count == 1)
  let actual = try JSONDecoder().decode(MicrophoneState.self, from: JSONEncoder().encode(states[0]))
  precondition(actual.wanted == active && actual == states[0])
  emit(active ? "use" : "idle", actual.grant!, actual.arm!)
}
func host(_ cancel: Bool, _ label: String) throws {
  var sound = MirrorSoundHandler()
  var microphone = MirrorMicHandler()
  let app = MirrorMicHandler.ReceivingApp(pid: 41, bundleID: "example.receiver",
    bundlePath: "/Example.app", name: "Example", launchedAt: 900)
  let epoch = UUID(), picture = UUID()
  let mirror = MirrorMicHandler.Mirror(owner: 1, generation: picture, epoch: epoch, display: 7, device: label)
  var now = 10.0
  @discardableResult
  func audio(_ event: MirrorSoundHandler.Event) -> [MirrorSoundHandler.Effect] {
    now += 0.1
    return sound.handle(event, at: now)
  }
  @discardableResult
  func mic(_ event: MirrorMicHandler.Event) -> [MirrorMicHandler.Effect] {
    now += 0.1
    return microphone.handle(event, at: now)
  }
  audio(.picture(.init(owner: 1, generation: picture, epoch: epoch, display: 7,
    launchID: UUID().uuidString.lowercased(), device: label)))
  audio(.devicePlaysSound(true))
  audio(.unlocked(true))
  audio(.foreground(true))
  audio(.sendAudio(true))
  mic(.mirror(mirror))
  mic(.driverReady(true))
  mic(.switchOn(true))
  mic(.runningApps([app]))
  mic(.unlocked(true))
  mic(.foreground(true))
  precondition(sound.admission == nil && microphone.armAdmission == nil)
  audio(.consent(.allowOnce, revision: sound.revision))
  precondition(microphone.phase == .unavailable)
  mic(.select(app, revision: microphone.revision))
  mic(.confirm(app, revision: microphone.revision))
  let granted = mic(.allowOnce(revision: microphone.revision))
  let projections = granted.compactMap { value -> MicrophoneState? in
    if case let .microphone(status) = value { return status }
    return nil
  }
  precondition(projections.count == 1)
  let summary = try JSONDecoder().decode(MicrophoneState.self, from: JSONEncoder().encode(projections[0]))
  let target = summary.recipient!
  precondition(target.name == app.name && target.bundleID == app.bundleID && target.pid == app.pid)
  precondition(target == microphone.recipient && MirrorSound.isToken(target.launchID))
  guard case let .offered(g) = sound.phase, case let .offered(m) = microphone.phase else { fatalError("No offer") }
  precondition(g != m && sound.admission == nil && microphone.admission == nil)
  let grant = g.uuidString.lowercased()
  let token = m.uuidString.lowercased()
  precondition(summary.grant == token && summary.arm == nil && !summary.wanted)
  emit("offers", grant, token, picture.uuidString.lowercased(),
       target.name, target.bundleID, target.launchID, String(target.pid))
  let line = take("listen", 3)
  precondition(line[1] == grant)
  let sub = line[2]
  func listen(_ selected: Bool) throws -> [MirrorSoundHandler.Effect] {
    let value = ScopedAudioListen(grant: grant, listen: selected, subscription: sub)
    let decoded = MirrorSound.Listen(try JSONEncoder().encode(value))!
    precondition(decoded.message == value)
    return audio(.listen(decoded.message))
  }
  let started = try listen(true)
  precondition(started == [.start(grant: g, subscription: UUID(uuidString: sub)!)])
  let listening = sound.admission!
  precondition(microphone.armAdmission == nil)
  if cancel {
    let oldRevision = microphone.revision
    let other = MirrorMicHandler.ReceivingApp(pid: app.pid, bundleID: app.bundleID,
      bundlePath: app.bundlePath, name: app.name, launchedAt: 1200)
    let retired = mic(.appEnded(app))
    precondition(microphone.recipient == nil && !microphone.runningApps.contains(app))
    mic(.runningApps([other]))
    mic(.select(app, revision: microphone.revision))
    precondition(microphone.choice == nil)
    mic(.confirm(app, revision: microphone.revision))
    precondition(microphone.selected == nil && microphone.choice == nil)
    precondition(retired.contains(.offer(grant: nil)) && retired.contains(.bind(nil)))
    precondition(mic(.allowOnce(revision: oldRevision)).isEmpty)
    precondition(microphone.phase == .unavailable && sound.admits(listening))
    emit("withdraw")
    _ = take("silent", 1)
    precondition(microphone.armAdmission == nil && sound.admits(listening))
  } else {
    emit("allow")
    let offer = take("offer", 3)
    precondition(offer[1] == token)
    let arm = MirrorMic.Token(offer[2])!
    let mt = MirrorMic.Token(token)!
    let idle = mic(.arm(roundTrip(.init(grant: mt, arm: arm, inner: .format(MicrophoneFormat())))))
    let tuple = microphone.armAdmission!
    let format = roundTrip(.init(grant: mt, arm: arm,
      inner: .format(.epoch(1, primingFrames: 240, cookie: Data([1])))))
    precondition(microphone.admission == nil && microphone.takes(format) == nil)
    try sendState(idle, false)
    _ = take("silent", 1)
    let demand = mic(.appReadsInput(true, admission: tuple))
    precondition(demand.contains(.startCapture))
    try sendState(demand, true)
    let opened = take("capture", 3)
    precondition(opened == ["capture", token, arm.text])
    let live = microphone.admission!
    precondition(live.app == app && microphone.takes(format) != nil)
    // A copy exercises a Mac-side withdrawal from this same demanding arm.
    var remote = microphone
    let withdrawn = remote.handle(.appReadsInput(false, admission: tuple), at: now + 1)
    precondition(withdrawn.contains(.microphone(nil)) && withdrawn.contains(.bind(nil)))
    precondition(remote.admission == nil && remote.recipient == nil)
    emit("emptyState")
    precondition(take("closed", 3) == ["closed", token, arm.text])
    emit("endMic")
    precondition(take("end", 3) == ["end", token, arm.text])
    let end = roundTrip(.init(grant: mt, arm: arm, inner: .end))
    precondition(microphone.takes(end) == .end)
    let result = mic(.arm(end))
    precondition(result.contains(.stopCapture) && result.contains(.fence) && result.contains(.bind(nil)))
    precondition(!microphone.admits(live) && microphone.takes(format) == nil)
    precondition(mic(.appReadsInput(true, admission: tuple)).isEmpty && mic(.arm(end)).isEmpty)
    precondition(sound.admits(listening))
  }
  emit("endSound")
  precondition(take("stop", 3) == ["stop", grant, sub])
  let stopped = try listen(false)
  precondition(stopped.contains(.stop) && !sound.admits(listening))
  let replay = try listen(true)
  precondition(replay.isEmpty && microphone.armAdmission == nil)
  emit("done")
}
func apple(_ cancel: Bool) {
  let offered = take("offers", 8)
  let g = offered[1], m = offered[2]
  let display = "44444444-4444-4444-8444-444444444444"
  let owner = MirrorAudioOwner(epoch: 1, focusId: "preview", display: display,
    picture: .init(owner: 1, generation: 1, scope: offered[3], request: nil, windowId: nil))
  let grant = MirrorSoundGrant(token: g, display: display, picture: owner.picture)
  let app = MirrorMicRecipient(name:offered[4], bundleID:offered[5], launchID:offered[6], pid:Int32(offered[7])!)
  precondition(app.isValid)
  let mic = MirrorMicGrant(token: m, display: display, picture: owner.picture, recipient: app)
  let s = UUID().uuidString.lowercased(), a = UUID().uuidString.lowercased()
  var client = MirrorAudioDecision()
  let entry = client.reconcile(owner:owner, foreground:true,soundGrant:grant,micGrant:mic)
  precondition(entry == MirrorAudioEffects())
  let started = client.listen(owner: owner, foreground: true, grant: grant, subscription: s)
  precondition(started == MirrorAudioEffects(sound: [.beginPlayback(grant: g, subscription: s)]))
  let consent = client.shareMicrophone(owner: owner, foreground: true, grant: mic, permission: .undetermined,
    availability: .available, arm: a, revision: "test")
  precondition(consent == MirrorAudioEffects(mic: [.requestPermission(arm: a)]))
  emit("listen", g, s)
  func resolve() -> MirrorAudioEffects {
    client.microphonePermissionResolved(.granted, owner: owner, foreground: true, grant: mic,
      availability: .available, arm: a, revision: "test")
  }
  if cancel {
    _ = take("withdraw", 1)
    let withdrawal = client.reconcile(owner: owner, foreground: true, soundGrant: grant, micGrant: nil)
    precondition(withdrawal == MirrorAudioEffects() && resolve() == MirrorAudioEffects() && client.mic.phase == .off)
    emit("silent")
  } else {
    _ = take("allow", 1)
    precondition(resolve() == MirrorAudioEffects(mic: [.sendOffer(grant: m, arm: a)]))
    emit("offer",m,a)
    let waiting = take("idle",3)
    let idle = client.microphoneState(.init(inUse: false, grant: waiting[1], arm: waiting[2]), owner: owner)
    precondition(idle == MirrorAudioEffects())
    emit("silent")
    let demand = take("use",3)
    let capture = client.microphoneState(.init(inUse: true, grant: demand[1], arm: demand[2]), owner: owner)
    precondition(capture == MirrorAudioEffects(mic: [.beginCapture(grant:m, arm:a)]))
    emit("capture",m,a)
    _ = take("emptyState",1)
    var lost = client
    let close = lost.microphoneState(.init(inUse:false,grant:nil,arm:nil),owner:owner)
    precondition(close == MirrorAudioEffects(mic:[.endCapture(grant:m,arm:a),.sendEnd(grant:m,arm:a)]))
    precondition(lost.mic.phase == .off && lost.sound.phase == client.sound.phase)
    emit("closed",m,a)
    _ = take("endMic",1)
    let ended = client.stopMicrophone(owner: owner, arm: a)
    precondition(ended == MirrorAudioEffects(mic: [.endCapture(grant:m, arm:a), .sendEnd(grant:m, arm:a)]))
    precondition(client.microphoneState(.init(inUse: true, grant: m, arm: a), owner: owner).mic.isEmpty)
    emit("end",m,a)
  }
  _ = take("endSound",1)
  let stopped = client.stopSound(owner: owner, subscription: s)
  precondition(stopped == MirrorAudioEffects(sound:[.endPlayback(grant:g,subscription:s)]))
  precondition(client.sound.phase == .off && client.mic.phase == .off)
  emit("stop",g,s)
}
@main
struct Exchange {
  static func main() throws {
    let argv = CommandLine.arguments
    precondition(argv.count == 4)
    switch argv[1] {
    case "host": try host(argv[2] == "cancel",argv[3])
    case "client": apple(argv[2] == "cancel")
    default: fatalError("Unexpected role")
    }
  }
}
