import Foundation
import Network

// This connection is never started. The receiver gets offers directly and uses a dry sink.
let queue = DispatchQueue(label: "check.scoped-microphone")
let output = MicrophoneTestOutput(hook: .init(sink: .dry, appFile: nil, setupFile: nil, log: false), queue: queue)
let receiver = MicrophoneReceiver(queue: queue, output: output, gate: LockGate())
let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
let connectionID = ObjectIdentifier(connection)
let publication = ScopedPublication()
var states: [String] = []

receiver.onStates = { batch in
    if let state = batch[connectionID] ?? nil { states.append(state.state) }
}
receiver.start(switchOn: true)
receiver.joined(connection, key: Data(repeating: 0xA1, count: 32), paired: true, name: "Fixture peer", away: false)
queue.sync {}
precondition(states.last == MicrophoneState.idle, "a paired socket accepts microphone offers")

func grant(microphone: Bool = true) -> UUID {
    let generation = UUID()
    publication.prepare(.init(generation: generation, recipient: connectionID, clipboard: !microphone, microphone: microphone))
    precondition(publication.activate(generation))
    return generation
}

func stop(_ generation: UUID, keep: Bool) {
    precondition(publication.revoke(generation))
    receiver.fence()
    if ScopedPublication.cutsConnection(windowSwitch: false, keepConnection: keep, retainForLock: false) {
        receiver.revoked(connection)
    }
    receiver.bind(.none)
    queue.sync {}
}

func offer(in generation: UUID) {
    let offer = MicrophoneMessage.format(.init()).serialized()!
    let message = StreamMessage(kind: .microphone, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: offer)
    receiver.received(message, from: connection, arrived: .unlocked) {
        publication.allows(.microphone, to: connectionID, generation: generation)
    }
    queue.sync {}
}

let original = grant()
stop(original, keep: true)
offer(in: original)
precondition(states.last == MicrophoneState.idle, "a retired publication is silent and pairing stays live")
let clipboardOnly = grant(microphone: false)
offer(in: clipboardOnly)
precondition(states.last == MicrophoneState.idle, "a grant without the microphone permission refuses offers")
let rollback = grant()
precondition(!publication.revoke(original), "an old generation cannot revoke the replacement grant")
let other = ObjectIdentifier(NWConnection(host: "127.0.0.1", port: 9, using: .tcp))
precondition(!publication.allows(.microphone, to: other, generation: rollback), "a grant is not shared with another connection")
offer(in: original)
precondition(states.last == MicrophoneState.idle, "a retired generation is still refused under a replacement grant")
offer(in: rollback)
precondition(states.last == MicrophoneState.inUse, "a fresh scoped offer works after rollback without trust-list sync")
stop(rollback, keep: false)
precondition(states.last == MicrophoneState.unpaired, "cutting the socket revokes receiver pairing")
offer(in: grant())
precondition(states.last == MicrophoneState.unpaired, "an unpaired receiver will not accept even a new publication's offer")
receiver.syncPaired([connectionID: true])
queue.sync {}
precondition(states.last == MicrophoneState.idle, "a trust-list sync pairs a revoked connection again")

print("scoped-microphone receiver: 10 checks, 0 failed")
