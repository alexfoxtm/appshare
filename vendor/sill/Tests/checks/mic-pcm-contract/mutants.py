"""The PCM contract of the phone microphone's packets (Microphone.swift, MicrophonePolicy.swift): each mutant
changes one codec fact, is compiled with the check and must fail it.
usage: mutants.py WORKTREE"""
import os, shutil, subprocess, sys, tempfile
WT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
MW = "Microphone.swift"
MP = "MicrophonePolicy.swift"
MUTANTS = [
    # The packet.
    ("the PCM codec renamed", MW, 'public static let pcmS16LE = "pcm-s16le"', 'public static let pcmS16LE = "pcm-s16be"'),
    ("PCM named as AAC-ELD", MW, 'public static let pcmS16LE = "pcm-s16le"', "public static let pcmS16LE = aacELD"),
    ("44.1 kHz", MW, "public static let sampleRate = 48_000", "public static let sampleRate = 44_100"),
    ("stereo", MW, "public static let channels = 1", "public static let channels = 2"),
    ("512 frames a packet", MW, "public static let framesPerPacket = 480", "public static let framesPerPacket = 512"),
    ("five packets a message", MW, "public static let packetsPerMessage = 10", "public static let packetsPerMessage = 5"),
    ("PCM at 64 kbps", MW, "public static let pcmBitrate = 768_000", "public static let pcmBitrate = 64_000"),
    ("the host no longer takes PCM", MW, "public static let hostTakes = [aacELD, pcmS16LE]", "public static let hostTakes = [aacELD]"),
    # The epoch's format.
    ("AAC-ELD without its cookie taken", MW, "&& f.primingFrames != nil && f.epoch != nil && f.cookie != nil",
     "&& f.primingFrames != nil && f.epoch != nil"),
    ("the PCM bitrate refused", MW, "(f.bitrate == nil || f.bitrate == MicrophoneCodec.pcmBitrate)", "f.bitrate == nil"),
    ("a PCM epoch's frame length unchecked", MW,
     "&& f.framesPerPacket == MicrophoneCodec.framesPerPacket && f.primingFrames == 0",
     "&& f.framesPerPacket != nil && f.primingFrames == 0"),
    ("priming allowed on PCM", MW,
     "&& f.framesPerPacket == MicrophoneCodec.framesPerPacket && f.primingFrames == 0",
     "&& f.framesPerPacket == MicrophoneCodec.framesPerPacket && f.primingFrames != nil"),
    ("a cookie allowed on PCM", MW,
     "&& f.epoch != nil && f.cookie == nil && (f.bitrate == nil || f.bitrate == MicrophoneCodec.pcmBitrate)",
     "&& f.epoch != nil && (f.bitrate == nil || f.bitrate == MicrophoneCodec.pcmBitrate)"),
    ("any PCM bitrate accepted", MW, "(f.bitrate == nil || f.bitrate == MicrophoneCodec.pcmBitrate)",
     "(f.bitrate == nil || f.bitrate != 0)"),
    ("a PCM epoch without an epoch", MW, "&& f.epoch != nil && f.cookie == nil", "&& f.cookie == nil"),
    # One write in flight.
    ("300 ms unsent", MP, "public static let maxUnsentSeconds = 0.2", "public static let maxUnsentSeconds = 0.3"),
]
caught = 0
for name, file, old, new in MUTANTS:
    with tempfile.TemporaryDirectory() as t:
        src = os.path.join(t, "StreamProtocol"); shutil.copytree(os.path.join(WT, "Sources/StreamProtocol"), src)
        path = os.path.join(src, file); text = open(path).read()
        if text.count(old) != 1:
            print(f"{name}: NOT APPLIED (pattern found {text.count(old)} times)"); continue
        open(path, "w").write(text.replace(old, new, 1))
        files = [os.path.join(src, f) for f in sorted(os.listdir(src)) if f.endswith(".swift")]
        exe = os.path.join(t, "check")
        c = subprocess.run(["swiftc", "-O", "-package-name", "sill", *files, os.path.join(HERE, "main.swift"), "-o", exe],
                           capture_output=True, text=True)
        if c.returncode != 0:
            print(f"{name}: did not compile\n{c.stderr[:400]}"); continue
        try:
            r = subprocess.run([exe], capture_output=True, text=True, timeout=300)
            code, out = r.returncode, r.stdout
        except subprocess.TimeoutExpired:
            code, out = -1, "FAIL timed out"
        failed = [l for l in out.splitlines() if l.startswith("FAIL")]
        if code != 0:
            caught += 1
            print(f"{name}: caught ({failed[0][:100] if failed else f'exit status {code}'})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
