# `mirror-audio-approval`

**Checks:** A Full Screen Mirror's whole-Mac sound is armed only by the Mac's own answer, never by
a capability in the viewer's Hello. A legacy viewer that negotiated `scopedAudio` for a window
share (so its Mirror grant carried `appAudio` from the Hello) cannot subscribe, and gets no kind 43:
its Mirror audio is unavailable. The Mac's approved request is the one arm; a fresh token is not.
Sound withdrawal and Stop clear the subscription and the sound. An independent window-share
grant keeps its own hello-based listen rule. The Mirror microphone is the same: a refused arm
leaves the publication's microphone flag false and its request empty (even after an earlier
approval), and a route that comes back unavailable or failed withdraws the grant it was given, so
no kind 48 packets are admitted. The production source is read for the wiring the pure state
cannot see: the Mirror grant starts `appAudio: false`, and `MirrorAudioState` stays behind
`mirrorControlConsent`.

**Compiles:** `ScopedPublication.swift`, `MirrorMicrophoneApproval.swift`, the real stream message
kinds, `Audio.swift` and `AudioSourceRule.swift`. Synthetic identities only, no sound, display or
device.
