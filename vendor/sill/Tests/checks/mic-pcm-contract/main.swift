import Foundation

// The phone microphone's packets on the wire (kind 48, Sources/StreamProtocol/Microphone.swift): PCM s16le,
// 48 kHz, mono, 10 ms, one write in flight. Sources/StreamProtocol compiled into this binary:
//   swiftc -O -package-name sill Sources/StreamProtocol/*.swift Tests/checks/mic-pcm-contract/main.swift -o check
// A later change that swaps in another codec, rate, channel count or packet length fails here, and so does one
// that lets the sender grow its queue of unwritten messages.
var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL (line \(line)): \(what())") }
}
typealias C = MicrophoneCodec
typealias F = MicrophoneFormat
typealias M = MicrophoneMessage

func roundTrips(_ m: M) -> Bool { m.serialized().flatMap(M.parse) == m }

/// A PCM epoch: canonical by default, and one field changed for each case that must be refused.
func pcm(codec: String = C.pcmS16LE, rate: Int? = 48_000, channels: Int? = 1, frames: Int? = 480,
         priming: Int? = 0, bitrate: Int? = nil, epoch: Int? = 7, cookie: Data? = nil) -> F {
    F(format: AudioFormat(codec: codec, sampleRate: rate, channels: channels, framesPerPacket: frames,
                          primingFrames: priming, bitrate: bitrate, epoch: epoch, cookie: cookie))
}

// MARK: - The packet: PCM s16le, 48 kHz, mono, 10 ms

check(C.pcmS16LE == "pcm-s16le", "the PCM codec is pcm-s16le, not \(C.pcmS16LE)")
check(C.pcmS16LE != C.aacELD, "PCM is not AAC-ELD: a swap fails here")
check(C.sampleRate == 48_000, "48 kHz, not \(C.sampleRate)")
check(C.channels == 1, "mono, not \(C.channels) channels")
check(C.framesPerPacket == 480, "480 frames a packet, not \(C.framesPerPacket)")
let packetSeconds = Double(C.framesPerPacket) / Double(C.sampleRate)
check(packetSeconds == 0.010, "a packet is 10 ms (\(packetSeconds) s)")
let pcmBytes = C.framesPerPacket * C.channels * MemoryLayout<Int16>.size
check(pcmBytes == 960, "a PCM packet is 960 bytes (\(pcmBytes))")
check(C.pcmBitrate == pcmBytes * 8 * 100, "768 kbps is 960 bytes every 10 ms (\(C.pcmBitrate))")
check(C.packetsPerMessage == 10, "ten packets a message, not \(C.packetsPerMessage)")
check(Double(C.packetsPerMessage) * packetSeconds == 0.1, "a write is a 100 ms capture buffer")
check(C.hostTakes.contains(C.pcmS16LE), "the Mac takes PCM (\(C.hostTakes))")
check(C.choose(taken: [C.pcmS16LE], makes: [C.pcmS16LE]) == C.pcmS16LE, "a PCM-making device with a PCM-taking Mac chooses it")
check(C.choose(taken: ["opus"], makes: [C.pcmS16LE]) == nil, "another codec is not chosen")

// MARK: - The epoch's format: PCM, and nothing else in its shape

let canonical = pcm()
check(canonical.isValid && canonical.isEpoch, "the canonical PCM epoch is valid")
check(canonical.format.codec == C.pcmS16LE && canonical.format.sampleRate == C.sampleRate
      && canonical.format.channels == C.channels && canonical.format.framesPerPacket == C.framesPerPacket
      && canonical.format.primingFrames == 0 && canonical.format.cookie == nil && canonical.format.epoch == 7,
      "its fields: \(canonical)")
check(roundTrips(.format(canonical)), "the PCM epoch goes on the wire and back")
if case .format(let f)? = M.parse(M.format(canonical).serialized() ?? Data()) {
    check(f.isValid && f.format.codec == C.pcmS16LE, "what the Mac reads is the PCM epoch")
} else {
    check(false, "the PCM epoch does not parse")
}
check(pcm(bitrate: C.pcmBitrate).isValid, "768 kbps is accepted with PCM")
let refused: [(String, F)] = [
    ("a swapped codec", pcm(codec: "opus")),
    ("AAC-ELD in PCM's shape", pcm(codec: C.aacELD)),
    ("44.1 kHz", pcm(rate: 44_100)),
    ("stereo", pcm(channels: 2)),
    ("512 frames", pcm(frames: 512)),
    ("priming", pcm(priming: 240)),
    ("a cookie", pcm(cookie: Data([0xF8, 0xF0]))),
    ("64 kbps", pcm(bitrate: 64_000)),
    ("no epoch", pcm(epoch: nil)),
]
for (name, f) in refused { check(!f.isValid, "\(name) is refused") }
let swapped = Data([M.typeFormat]) + Data(#"{"channels":1,"codec":"opus","epoch":7,"framesPerPacket":480,"primingFrames":0,"sampleRate":48000}"#.utf8)
check(M.parse(swapped) == nil, "a type 1 that names another codec is not a PCM epoch")

// MARK: - One write in flight

let packet = Data(repeating: 0x5A, count: pcmBytes)
let buffer = AudioPackets(epoch: 7, seq: 0, segmentStart: true, packets: Array(repeating: packet, count: C.packetsPerMessage))
let write = M.packets(buffer)
check(write.serialized()?.count == AudioPackets.headerBytes + C.packetsPerMessage * (2 + pcmBytes),
      "one write: a header and ten packets")
if let payload = write.serialized() {
    check(payload.count <= M.maxPacketsPayload, "the write is within the wire's cap (\(payload.count))")
    check(2 * payload.count > M.maxPacketsPayload, "the cap holds one full PCM write, not two (\(payload.count) of \(M.maxPacketsPayload))")
    check(M.parse(payload) == write, "the write arrives whole, in one message")
    if case .packets(let p)? = M.parse(payload) {
        check(p.packets.count == C.packetsPerMessage && p.packets.allSatisfy { $0.count == pcmBytes }, "ten 960-byte packets")
        check(p.seq + UInt32(p.packets.count) == 10, "the seq counts packets, so the next write starts at 10")
    }
}
check(MicrophonePolicy.maxUnsentSeconds == 0.2 && MicrophonePolicy.maxUnsentMessages == 2,
      "one write in flight and one waiting: two unsent messages (\(MicrophonePolicy.maxUnsentMessages))")
check(Double(MicrophonePolicy.maxUnsentMessages) * Double(C.packetsPerMessage) * packetSeconds == MicrophonePolicy.maxUnsentSeconds,
      "the unsent bound is counted in 10 ms packets, not guessed")

print("mic-pcm-contract: \(checks) checks, \(failures) failed")
if failures > 0 { exit(1) }
