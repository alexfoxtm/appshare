import Foundation

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

// Retain all three objects so their ObjectIdentifiers stay distinct.
let ownerObject = NSObject()
let watcherObject = NSObject()
let siblingObject = NSObject()
let owner = ObjectIdentifier(ownerObject)
let watcher = ObjectIdentifier(watcherObject)
let sibling = ObjectIdentifier(siblingObject)
let generation = UUID()
let epoch = UUID()
let watcherGeneration = UUID()
let watcherEpoch = UUID()
let siblingGeneration = UUID()
let siblingEpoch = UUID()
let fence = ScopedPublication()
let grant = ScopedPublication.Grant(generation: generation, recipient: owner, clipboard: true,
                                    microphone: true, control: true, appAudio: true, mirrorDisplay: 1)

fence.prepare(grant)
check(fence.bindCapture(epoch, generation: generation), "the owner's capture binds")
check(!fence.allowsMirror(display: 1, generation: generation, epoch: epoch, to: owner),
      "no owner capture before activation")
check(fence.activateCapture(epoch, generation: generation), "the owner's capture activates")
check(fence.setMirrorInput(true, generation: generation, epoch: epoch), "the owner's scope is minted")
let ownerScope = fence.mirrorInputScope(for: owner, generation: generation)
check(ownerScope != nil, "the owner holds the scope")
check(fence.mirrorInputScope(for: owner, generation: watcherGeneration) == nil,
      "another generation gets no input scope")
check(!fence.allowsMirror(display: 2, generation: generation, epoch: epoch, to: owner),
      "the owner's wrong display is refused")
check(!fence.allowsMirror(display: 1, generation: watcherGeneration, epoch: epoch, to: owner),
      "the owner's wrong generation is refused")
check(!fence.allowsMirror(display: 1, generation: generation, epoch: watcherEpoch, to: owner),
      "the owner's wrong epoch is refused")
check(!fence.addIndependentMirror(owner, display: 2, generation: UUID(), epoch: UUID()), "owner collision")
check(!fence.addIndependentMirror(watcher, display: 2, generation: generation, epoch: UUID()), "owner generation collision")
check(!fence.addIndependentMirror(watcher, display: 2, generation: UUID(), epoch: epoch), "owner epoch collision")
check(!fence.isIndependentMirror(watcher), "failed registration grants nothing")

check(fence.addIndependentMirror(watcher, display: 2, generation: watcherGeneration, epoch: watcherEpoch),
      "a second viewer starts a separate capture")
check(!fence.addIndependentMirror(watcher, display: 3, generation: UUID(), epoch: UUID()), "duplicate recipient")
check(!fence.addIndependentMirror(sibling, display: 2, generation: watcherGeneration, epoch: UUID()), "duplicate generation")
check(!fence.addIndependentMirror(sibling, display: 2, generation: UUID(), epoch: watcherEpoch), "duplicate epoch")
check(fence.addIndependentMirror(sibling, display: 2, generation: siblingGeneration, epoch: siblingEpoch),
      "another viewer can independently select the same display")
check(Set(fence.independentMirrorIDs) == [watcher, sibling], "both independent viewers are registered")
check(fence.isIndependentMirror(watcher, generation: watcherGeneration), "the viewer owns its generation")
check(!fence.isIndependentMirror(watcher, generation: siblingGeneration), "the sibling generation belongs to someone else")

for kind: StreamMessageKind in [.frame, .parameterSets, .windowList] {
    check(fence.allows(kind, to: watcher, generation: watcherGeneration), "the viewer receives its own \(kind)")
    check(!fence.allows(kind, to: watcher), "the viewer rejects unstamped \(kind)")
    check(!fence.allows(kind, to: watcher, generation: generation), "the viewer cannot receive the owner's \(kind)")
    check(!fence.allows(kind, to: sibling, generation: watcherGeneration), "the sibling cannot receive the viewer's \(kind)")
    check(!fence.allows(kind, to: owner, generation: watcherGeneration), "the owner cannot receive the viewer's \(kind)")
}
for kind: StreamMessageKind in [.input, .changeSettings, .hostSettings, .clipboard, .microphone,
                                .audio, .scopedFieldFocus, .macMenu, .scopedAudioListen] {
    check(!fence.allows(kind, to: watcher, generation: watcherGeneration), "the viewer never receives \(kind)")
}
check(fence.allowsMirror(display: 1, generation: generation, epoch: epoch, to: owner), "the owner keeps its display")
check(fence.allowsMirror(display: 2, generation: watcherGeneration, epoch: watcherEpoch, to: watcher), "own capture")
check(!fence.allowsMirror(display: 2, generation: nil, epoch: watcherEpoch, to: watcher), "missing generation")
check(!fence.allowsMirror(display: 2, generation: watcherGeneration, epoch: nil, to: watcher), "missing epoch")
check(!fence.allowsMirror(display: 1, generation: generation, epoch: epoch, to: watcher), "no owner capture")
check(!fence.allowsMirror(display: 2, generation: watcherGeneration, epoch: watcherEpoch, to: sibling), "wrong recipient")
check(!fence.allowsMirror(display: 1, generation: watcherGeneration, epoch: watcherEpoch, to: watcher), "wrong display")
check(!fence.allowsMirror(display: 2, generation: siblingGeneration, epoch: watcherEpoch, to: watcher), "wrong generation")
check(!fence.allowsMirror(display: 2, generation: watcherGeneration, epoch: siblingEpoch, to: watcher), "wrong epoch")
check(!fence.setMirrorInput(true, generation: watcherGeneration, epoch: watcherEpoch), "independent input cannot be enabled")
check(fence.mirrorInputScope(for: watcher, generation: watcherGeneration) == nil, "no independent input scope")
check(fence.mirrorInputScope(for: watcher, generation: generation) == nil, "no borrowed input scope")

fence.removeIndependentMirror(watcher, generation: watcherGeneration)
check(!fence.isIndependentMirror(watcher), "only the departing viewer is removed")
check(!fence.allows(.frame, to: watcher, generation: watcherGeneration), "queued frames stop on departure")
check(!fence.allowsMirror(display: 2, generation: watcherGeneration, epoch: watcherEpoch, to: watcher), "old capture stops")
check(!fence.allowsMirror(display: 1, generation: generation, epoch: epoch, to: watcher),
      "a non-recipient cannot pass for the owner's capture")
check(!fence.allows(.frame, to: watcher, generation: generation),
      "a former viewer cannot receive the owner's frames")
check(fence.allowsMirror(display: 2, generation: siblingGeneration, epoch: siblingEpoch, to: sibling), "sibling keeps watching")
check(fence.grant == grant && fence.mirrorInputScope(for: owner, generation: generation) == ownerScope,
      "arrival and departure preserve the owner's grant and input")

check(!fence.revoke(UUID()), "another generation cannot revoke the owner")
check(fence.revoke(generation), "the owner stops its own capture")
check(fence.allows(.frame, to: sibling, generation: siblingGeneration), "owner departure preserves sibling frames")
let replacementGeneration = UUID()
let replacementEpoch = UUID()
check(fence.addIndependentMirror(watcher, display: 3, generation: replacementGeneration, epoch: replacementEpoch),
      "a viewer can start without an owner")
fence.removeIndependentMirror(watcher, generation: watcherGeneration)
check(fence.allowsMirror(display: 3, generation: replacementGeneration, epoch: replacementEpoch, to: watcher),
      "late departure cannot stop a replacement")
check(!fence.allows(.frame, to: watcher, generation: watcherGeneration), "old frames cannot reach a replacement")

let nextGeneration = UUID()
fence.prepare(ScopedPublication.Grant(generation: nextGeneration, recipient: owner, clipboard: false, microphone: false))
check(fence.activate(nextGeneration), "a new owner publication starts")
check(fence.allows(.frame, to: sibling, generation: siblingGeneration), "owner replacement preserves sibling frames")
check(fence.allows(.frame, to: watcher, generation: replacementGeneration), "owner replacement preserves viewer frames")
fence.revokeCurrent()
check(fence.grant == nil && fence.independentMirrorIDs.isEmpty, "global Stop clears every publication")
check(!fence.contains(nextGeneration), "global Stop forgets the retired generation")
check(!fence.allows(.frame, to: watcher, generation: replacementGeneration), "global Stop blocks queued frames")
check(!fence.allowsMirror(display: 2, generation: siblingGeneration, epoch: siblingEpoch, to: sibling),
      "global Stop also blocks sibling capture")

// MARK: A departed owner hands its slot to the viewer still mirroring
//
// The survivor keeps its own capture (its frames and list still pass) and gains the
// primary grant, so the normal owner path can offer and mint input. The old owner's
// generation and scope are refused at once: nothing it queued can land after the move.

let oldOwnerObject = NSObject()
let waitingObject = NSObject()
let guestObject = NSObject()
let oldOwner = ObjectIdentifier(oldOwnerObject)
let waiting = ObjectIdentifier(waitingObject)
let guest = ObjectIdentifier(guestObject)
let ownerGeneration = UUID(), ownerEpoch = UUID()
let waitingGeneration = UUID(), waitingEpoch = UUID()
let handover = ScopedPublication()
let ownerGrant = ScopedPublication.Grant(generation: ownerGeneration, recipient: oldOwner,
                                         clipboard: false, microphone: false, mirrorDisplay: 1)
handover.prepare(ownerGrant)
check(handover.bindCapture(ownerEpoch, generation: ownerGeneration), "the owner's capture binds")
check(handover.activateCapture(ownerEpoch, generation: ownerGeneration), "the owner's capture activates")
check(handover.setMirrorInput(true, generation: ownerGeneration, epoch: ownerEpoch), "the owner's scope is minted")
let oldOwnerScope = handover.mirrorInputScope(for: oldOwner, generation: ownerGeneration)
check(oldOwnerScope != nil, "the owner holds the scope")
check(handover.addIndependentMirror(waiting, display: 1, generation: waitingGeneration, epoch: waitingEpoch),
      "a second device mirrors the same display")
check(!handover.isPromoted(waiting), "a spectator is not the owner")
check(!handover.isPromoted(oldOwner), "a normal owner is not promoted")
check(!handover.allows(.scopedFieldFocus, to: waiting, generation: waitingGeneration),
      "a spectator gets no input-adjacent kind")
check(handover.revoke(ownerGeneration), "the owner departs")
let promotedGrant = ScopedPublication.Grant(generation: waitingGeneration, recipient: waiting,
                                            clipboard: false, microphone: false, mirrorDisplay: 1)
check(!handover.promoteIndependentMirror(waiting, grant: promotedGrant, epoch: UUID()),
      "a promotion cannot name another epoch")
let wrongGenerationGrant = ScopedPublication.Grant(generation: UUID(), recipient: waiting,
                                                   clipboard: false, microphone: false, mirrorDisplay: 1)
check(!handover.promoteIndependentMirror(waiting, grant: wrongGenerationGrant, epoch: waitingEpoch),
      "a promotion cannot name another generation")
let wrongDisplayGrant = ScopedPublication.Grant(generation: waitingGeneration, recipient: waiting,
                                                clipboard: false, microphone: false, mirrorDisplay: 2)
check(!handover.promoteIndependentMirror(waiting, grant: wrongDisplayGrant, epoch: waitingEpoch),
      "a promotion cannot name another display")
check(handover.promoteIndependentMirror(waiting, grant: promotedGrant, epoch: waitingEpoch),
      "the survivor takes the owner slot")
check(handover.isPromoted(waiting), "the survivor is promoted")
check(handover.allows(.frame, to: waiting, generation: waitingGeneration), "its own frames still pass")
check(handover.allows(.windowList, to: waiting, generation: waitingGeneration), "its list passes as the owner's")
check(handover.mirrorInputScope(for: waiting, generation: waitingGeneration) == nil,
      "no input before the Mac grants it")
check(!handover.allows(.scopedFieldFocus, to: waiting, generation: waitingGeneration),
      "focus waits for minted input")
check(!handover.allows(.audio, to: waiting, generation: waitingGeneration),
      "a mirror grant carries no unapproved audio")
check(!handover.allows(.clipboard, to: waiting, generation: waitingGeneration),
      "a mirror grant carries no clipboard")
check(!handover.setMirrorInput(true, generation: ownerGeneration, epoch: waitingEpoch),
      "another generation cannot mint input")
check(!handover.setMirrorInput(true, generation: waitingGeneration, epoch: ownerEpoch),
      "the old epoch cannot mint input")
check(handover.setMirrorInput(true, generation: waitingGeneration, epoch: waitingEpoch),
      "the promoted capture mints input")
check(handover.allows(.scopedFieldFocus, to: waiting, generation: waitingGeneration),
      "minted input carries focus")
let promotedScope = handover.mirrorInputScope(for: waiting, generation: waitingGeneration)
check(promotedScope != nil && promotedScope != oldOwnerScope, "the scope rotates at the move")
check(handover.mirrorInputScope(for: oldOwner, generation: ownerGeneration) == nil,
      "the old owner's scope is gone")
check(!handover.allows(.input, to: oldOwner, generation: ownerGeneration),
      "the old generation is refused after the move")
check(!handover.promoteIndependentMirror(waiting, grant: promotedGrant, epoch: waitingEpoch),
      "a second promotion is refused while one is live")
check(!handover.promoteIndependentMirror(guest, grant: .init(generation: UUID(), recipient: guest,
                                                            clipboard: false, microphone: false), epoch: UUID()),
      "a connection with no running capture is never promoted")
handover.removeIndependentMirror(waiting, generation: waitingGeneration)
check(!handover.isPromoted(waiting) && handover.grant == nil, "the promoted grant ends with its capture")
check(handover.mirrorInputScope(for: waiting, generation: waitingGeneration) == nil,
      "no scope outlives the capture")

print("Independent Mirror viewers: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
