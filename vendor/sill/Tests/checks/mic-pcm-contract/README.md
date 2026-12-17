# `mic-pcm-contract`

**Checks:** the phone microphone's packets stay PCM s16le, 48 kHz, mono, 10 ms, one write in flight (kind 48, `Sources/StreamProtocol/Microphone.swift`): the codec string and 768 kbps, 480 frames a packet at 48 kHz (10 ms), 960 bytes a packet, ten packets (a 100 ms capture buffer) a message; a full PCM write fitting the wire's 16 KB cap while two do not; the unsent bound of two messages (the one in flight and one waiting) derived from those 10 ms packets; the canonical PCM epoch valid and round-tripping, and every change of codec, rate, channels, frames, priming, cookie, bitrate or epoch refused, including a type 1 that names another codec

**Compiles:** `Sources/StreamProtocol/*.swift` as one module with `main.swift`
