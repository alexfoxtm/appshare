import Foundation

let one = NSObject()
let two = NSObject()
let recipient = ObjectIdentifier(one)
let stranger = ObjectIdentifier(two)
let fence = ScopedPublication()
let first = UUID()
let grant = ScopedPublication.Grant(generation: first, recipient: recipient, clipboard: false, microphone: false)

fence.prepare(grant)
precondition(fence.grant == nil && !fence.allows(.frame, to: recipient, generation: first))
precondition(fence.activate(first))
precondition(!grant.permits(.input, from: recipient) && !grant.permits(.input, from: stranger))
precondition(!grant.permits(.clipboard, from: recipient) && !grant.permits(.microphone, from: recipient))
for kind: StreamMessageKind in [.frame, .parameterSets, .windowList, .hostSettings] {
    precondition(fence.allows(kind, to: recipient, generation: first))
    precondition(!fence.allows(kind, to: stranger, generation: first))
}
for kind: StreamMessageKind in [.thumbnail, .appList, .appIcon, .input, .clipboard, .microphone] {
    precondition(!fence.allows(kind, to: recipient, generation: first))
}
precondition(fence.revoke(first))
precondition(!fence.activate(first))
precondition(!fence.allows(.frame, to: recipient, generation: first))
let next = UUID()
let nextGrant = ScopedPublication.Grant(generation: next, recipient: stranger, clipboard: true, microphone: true,
                                         control: true)
fence.prepare(nextGrant)
precondition(fence.activate(next))
precondition(!nextGrant.permits(.input, from: recipient))
precondition(nextGrant.permits(.input, from: stranger) && nextGrant.permits(.clipboard, from: stranger))
for kind: StreamMessageKind in [.selectSource, .windowCommand, .nextDisplay, .gesture, .launchApp, .changeSettings] {
    precondition(!nextGrant.permits(kind, from: stranger))
}
precondition(!fence.revoke(first))
precondition(!fence.allows(.frame, to: stranger, generation: first))
precondition(!fence.allows(.clipboard, to: recipient))
precondition(!fence.allows(.microphone, to: recipient))
precondition(!fence.allows(.clipboard, to: stranger, generation: first))
precondition(!fence.allows(.microphone, to: stranger, generation: first))
precondition(fence.allows(.clipboard, to: stranger, generation: next))
precondition(fence.allows(.microphone, to: stranger, generation: next))

let recovering = ScopedPublication()
let recoveryGrant = ScopedPublication.Grant(generation: UUID(), recipient: recipient,
                                           clipboard: false, microphone: false, appAudio: true)
let initialCapture = UUID()
let replacementCapture = UUID()
let subscription = UUID()
recovering.prepare(recoveryGrant)
precondition(recovering.bindCapture(initialCapture, generation: recoveryGrant.generation))
precondition(recovering.activateCapture(initialCapture, generation: recoveryGrant.generation))
precondition(recovering.setListening(true, generation: recoveryGrant.generation, subscription: subscription))
precondition(recovering.endCapture(initialCapture, generation: recoveryGrant.generation, recoverable: true))
precondition(!recovering.allows(.audio, to: recipient, generation: recoveryGrant.generation))
precondition(!recovering.activate(recoveryGrant.generation))
precondition(recovering.bindCapture(replacementCapture, generation: recoveryGrant.generation))
precondition(!recovering.endCapture(initialCapture, generation: recoveryGrant.generation, recoverable: false))
precondition(recovering.activateCapture(replacementCapture, generation: recoveryGrant.generation))
precondition(recovering.subscription(for: recoveryGrant.generation) == subscription)
precondition(recovering.allows(.audio, to: recipient, generation: recoveryGrant.generation))
precondition(!recovering.allows(.audio, to: stranger, generation: recoveryGrant.generation))
precondition(recovering.endCapture(replacementCapture, generation: recoveryGrant.generation, recoverable: true))
precondition(!recovering.activateCapture(replacementCapture, generation: recoveryGrant.generation))
precondition(!recovering.setListening(true, generation: recoveryGrant.generation, subscription: UUID()))
precondition(recovering.setListening(false, generation: recoveryGrant.generation, subscription: subscription))
let finalCapture = UUID()
precondition(recovering.bindCapture(finalCapture, generation: recoveryGrant.generation))
precondition(recovering.endCapture(finalCapture, generation: recoveryGrant.generation, recoverable: false))
precondition(!recovering.contains(recoveryGrant.generation))
precondition(!recovering.bindCapture(UUID(), generation: recoveryGrant.generation))
precondition(!recovering.activate(recoveryGrant.generation))
precondition(recovering.subscription(for: recoveryGrant.generation) == nil)

// The network queue's decision on a waiting session's list (kind 202 titles): only the same connection, an
// unlocked Mac, a session not revoked, and the offer still live; a list without titles always goes.
let waiting = ObjectIdentifier(NSArray.self)
let offer = UUID()
precondition(!fence.admitsWaitingList(offer: offer, to: waiting, sameConnection: true, revoked: false, locked: false))
fence.setOffers([waiting: offer])
precondition(fence.offerIsLive(offer, for: waiting) && !fence.offerIsLive(offer, for: recipient))
precondition(fence.admitsWaitingList(offer: offer, to: waiting, sameConnection: true, revoked: false, locked: false))
precondition(!fence.admitsWaitingList(offer: offer, to: waiting, sameConnection: true, revoked: false, locked: true))
precondition(!fence.admitsWaitingList(offer: offer, to: waiting, sameConnection: false, revoked: false, locked: false))
precondition(!fence.admitsWaitingList(offer: offer, to: waiting, sameConnection: true, revoked: true, locked: false))
precondition(!fence.admitsWaitingList(offer: offer, to: recipient, sameConnection: true, revoked: false, locked: false))
precondition(!fence.admitsWaitingList(offer: UUID(), to: waiting, sameConnection: true, revoked: false, locked: false))
// A list queued before Stop, lock or a revocation: the offer is gone by the time the queue runs.
fence.setOffers([:])
precondition(!fence.admitsWaitingList(offer: offer, to: waiting, sameConnection: true, revoked: false, locked: false))
// The locked or empty list (no titles) still reaches every paired waiting session.
precondition(fence.admitsWaitingList(offer: nil, to: waiting, sameConnection: true, revoked: false, locked: true))
precondition(fence.admitsWaitingList(offer: nil, to: waiting, sameConnection: true, revoked: false, locked: false))
precondition(!fence.admitsWaitingList(offer: nil, to: waiting, sameConnection: false, revoked: false, locked: true))
// The sibling preview preference (kind 214) needs the live grant's recipient, never `control`:
// exactly the bar of the picture it enables. The single-window and Mirror branches refuse it,
// so it cannot open previews outside the ordinary one-window share.
let wire = ScopedPublication()
let wireGen = UUID()
let wireGrant = ScopedPublication.Grant(generation: wireGen, recipient: recipient, clipboard: false, microphone: false)
wire.prepare(wireGrant)
precondition(wire.activate(wireGen))
precondition(wireGrant.permits(.sessionThumbnailPreference, from: recipient))
precondition(!wireGrant.permits(.sessionThumbnailPreference, from: stranger))
let singleGrant = ScopedPublication.Grant(generation: UUID(), recipient: recipient, clipboard: false,
                                          microphone: false, singleWindowID: 42)
precondition(!singleGrant.permits(.sessionThumbnailPreference, from: recipient))
let mirrorGrant = ScopedPublication.Grant(generation: UUID(), recipient: recipient, clipboard: false,
                                           microphone: false, mirrorDisplay: 1)
precondition(!mirrorGrant.permits(.sessionThumbnailPreference, from: recipient))
// The picture itself (kind 213): the live grant plus its generation, no `control`.
precondition(wire.allows(.sessionThumbnail, to: recipient, generation: wireGen))
precondition(!wire.allows(.sessionThumbnail, to: stranger, generation: wireGen))
precondition(!wire.allows(.sessionThumbnail, to: recipient, generation: UUID()))
// `macInfo` is never a publication decision: the connection-level send path (`send(_:to:)` with
// its own route and lock fences) is its only crossing, so the gate refuses it for every grant,
// generation and recipient.
precondition(!wire.allows(.macInfo, to: recipient, generation: wireGen))
precondition(!wire.allows(.macInfo, to: recipient))
precondition(!wire.allows(.macInfo, to: stranger, generation: wireGen))
print("Scoped publication holds for two recipients, pending consent, active grant, Stop, and replacement; waiting lists carry titles only for a live offer on the same connection at an unlocked Mac.")
