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
print("Scoped publication holds for two recipients, pending consent, active grant, Stop, and replacement; waiting lists carry titles only for a live offer on the same connection at an unlocked Mac.")
