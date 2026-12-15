import Foundation

// The second-viewer fence, with no display, socket, host or input: the owner keeps the one
// Mirror grant, and an added spectator receives only the shared picture.

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

// Strong references: ObjectIdentifier is only a pointer value, and freed objects can reuse one.
let ownerObject = NSObject()
let watcherObject = NSObject()
let otherWatcherObject = NSObject()
let owner = ObjectIdentifier(ownerObject)
let watcher = ObjectIdentifier(watcherObject)
let otherWatcher = ObjectIdentifier(otherWatcherObject)
let generation = UUID()
let epoch = UUID()
let fence = ScopedPublication()
let grant = ScopedPublication.Grant(generation: generation, recipient: owner, clipboard: true,
                                    microphone: true, control: true, appAudio: true, mirrorDisplay: 1)

fence.prepare(grant)
check(!fence.addSpectator(watcher, generation: generation), "no spectator before the capture is live")
check(fence.bindCapture(epoch, generation: generation), "the capture binds")
check(fence.activateCapture(epoch, generation: generation), "the capture activates")
check(!fence.isSpectator(watcher), "a viewer is not a spectator until it joins")
check(!fence.allows(.frame, to: watcher, generation: generation), "no picture before it joins")
check(!fence.addSpectator(owner, generation: generation), "the owner is never its own spectator")
check(!fence.addSpectator(watcher, generation: UUID()), "only the live generation can be watched")
check(fence.addSpectator(watcher, generation: generation), "a second viewer joins the live picture")
check(fence.isSpectator(watcher, generation: generation), "the spectator names its picture")
check(!fence.isSpectator(watcher, generation: UUID()), "another generation is not this watch")

// The shared picture and the list that carries its view-only state, and nothing personal.
for kind: StreamMessageKind in [.frame, .parameterSets, .windowList] {
    check(fence.allows(kind, to: watcher, generation: generation), "the spectator gets \(kind)")
    check(!fence.allows(kind, to: watcher, generation: UUID()), "not \(kind) under another generation")
}
for kind: StreamMessageKind in [.input, .changeSettings, .hostSettings, .clipboard, .microphone,
                                .audio, .scopedFieldFocus, .macMenu, .scopedAudioListen] {
    check(!fence.allows(kind, to: watcher, generation: generation), "the spectator never gets \(kind)")
}
check(!fence.allows(.frame, to: otherWatcher, generation: generation), "a viewer that did not join gets nothing")

// Mirror admission is the owner's live display and epoch, for the owner or a joined spectator.
check(fence.allowsMirror(display: 1, generation: generation, epoch: epoch, to: owner), "the owner is admitted")
check(fence.allowsMirror(display: 1, generation: generation, epoch: epoch, to: watcher), "the spectator is admitted")
check(!fence.allowsMirror(display: 2, generation: generation, epoch: epoch, to: watcher), "never another display")
check(!fence.allowsMirror(display: 1, generation: generation, epoch: UUID(), to: watcher), "never another epoch")
check(!fence.allowsMirror(display: 1, generation: UUID(), epoch: epoch, to: watcher), "never another generation")

// The input scope stays the owner's alone.
check(fence.setMirrorInput(true, generation: generation, epoch: epoch), "the owner's scope is minted")
check(fence.mirrorInputScope(for: owner, generation: generation) != nil, "the owner holds the scope")
check(fence.mirrorInputScope(for: watcher, generation: generation) == nil, "the spectator holds no scope")
check(fence.grant == grant, "a spectator changes nothing of the owner's grant")

// Two spectators are independent: one leaving never ends the other or the owner.
check(fence.addSpectator(otherWatcher, generation: generation), "a third viewer joins too")
check(fence.spectatorIDs.count == 2, "both spectators are counted")
fence.removeSpectator(watcher)
check(!fence.isSpectator(watcher), "the one that left is gone")
check(fence.isSpectator(otherWatcher), "the other keeps watching")
check(fence.grant == grant, "leaving changes nothing of the owner's grant")
check(fence.allows(.frame, to: otherWatcher, generation: generation), "the remaining spectator still gets the picture")

// A new or revoked grant never leaves an old watch behind.
check(fence.revoke(generation), "the owner stops")
check(!fence.isSpectator(otherWatcher), "revoke ends every spectator")
check(!fence.allows(.frame, to: otherWatcher, generation: generation), "nothing goes after revoke")
check(!fence.allowsMirror(display: 1, generation: generation, epoch: epoch, to: otherWatcher), "no admission after revoke")

let windowGeneration = UUID()
let windowEpoch = UUID()
let windowFence = ScopedPublication()
windowFence.prepare(ScopedPublication.Grant(generation: windowGeneration, recipient: owner,
                                           clipboard: false, microphone: false, singleWindowID: 42))
check(windowFence.bindCapture(windowEpoch, generation: windowGeneration), "the window capture binds")
check(windowFence.activateCapture(windowEpoch, generation: windowGeneration), "the window capture activates")
check(!windowFence.addSpectator(watcher, generation: windowGeneration), "a non-Mirror grant has no spectators")

let replacement = ScopedPublication()
replacement.prepare(grant)
check(replacement.bindCapture(epoch, generation: generation), "the replacement binds")
check(replacement.activateCapture(epoch, generation: generation), "the replacement activates")
check(replacement.addSpectator(watcher, generation: generation), "the replacement takes a spectator")
let nextGeneration = UUID()
replacement.prepare(ScopedPublication.Grant(generation: nextGeneration, recipient: owner,
                                           clipboard: false, microphone: false, mirrorDisplay: 1))
check(!replacement.isSpectator(watcher), "a new prepared grant starts with no spectators")

print("Mirror spectators: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
