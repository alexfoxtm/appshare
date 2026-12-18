# `mirror-mic-stop`

**Checks:** a Mirror's microphone stop (`StreamCoordinator.stopMirrorAudio`, `clearMirrorMic`, `phoneMicrophoneStop`, `micAdvertisedChanged` and the 350 ms watch's stop condition, copied verbatim from `Sources/SillHost/StreamCoordinator.swift` and driven with fakes): a phone mic armed during a Mirror is disarmed both when Use device microphones goes off (the receiver advertises 0) and when the driver goes away, the default-input route ends, the phone is sent `microphone.stopped` once, and the watch has nothing left to repeat. It does not depend on `mirrorMicApp`, which nothing assigns. Opens no audio device and starts no host.

**Compiles:** nothing but the generated harness and `main.swift`; `harness.py` copies the checked functions out of the coordinator.
