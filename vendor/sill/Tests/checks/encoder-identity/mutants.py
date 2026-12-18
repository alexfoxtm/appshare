"""Each mutant of EncoderIdentity.swift changes one behavior in its own copy of the sources
(under .build/checks/encoder-identity/mutants/, never the file itself); the encoder-identity
check (main.swift here) must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
ENCODER = "Sources/SillHost/EncoderIdentity.swift"
OUT = os.path.join(ROOT, ".build", "checks", "encoder-identity", "mutants")

MUTANTS = [
    # What a Bool? from VideoToolbox means.
    ("a hardware identity is read as software",
     "case true?: self = .hardware", "case true?: self = .software"),
    ("a software identity is read as hardware",
     "case false?: self = .software", "case false?: self = .hardware"),
    ("an unread identity is called software",
     "case nil: self = .unknown", "case nil: self = .software"),
    ("an unread identity is called hardware",
     "case nil: self = .unknown", "case nil: self = .hardware"),
    ("a hardware identity is unknown",
     "case true?: self = .hardware", "case true?: self = .unknown"),
    ("a software identity is unknown",
     "case false?: self = .software", "case false?: self = .unknown"),

    # The raw VideoToolbox read.
    ("a failed read is accepted",
     "guard status == noErr, let value,", "guard let value,"),
    ("the status is inverted",
     "guard status == noErr, let value,", "guard status != noErr, let value,"),
    ("a non-boolean value is accepted",
     "CFGetTypeID(value) == CFBooleanGetTypeID()", "true"),
    ("a boolean value is rejected",
     "CFGetTypeID(value) == CFBooleanGetTypeID()",
     "CFGetTypeID(value) != CFBooleanGetTypeID()"),
    ("the measured Bool is flipped",
     "return EncoderIdentity((value as? NSNumber)?.boolValue)",
     "return EncoderIdentity((value as? NSNumber)?.boolValue != true)"),
    ("every value is hardware",
     "return EncoderIdentity((value as? NSNumber)?.boolValue)", "return .hardware"),
    ("every value is software",
     "return EncoderIdentity((value as? NSNumber)?.boolValue)", "return .software"),
    ("the measured identity ignores the value",
     "return EncoderIdentity((value as? NSNumber)?.boolValue)", "return EncoderIdentity(nil)"),

    # The Bool the identity carries.
    ("a hardware identity does not say true",
     "case .hardware: return true", "case .hardware: return nil"),
    ("a software identity does not say false",
     "case .software: return false", "case .software: return nil"),
    ("an unknown identity claims software",
     "case .unknown: return nil", "case .unknown: return false"),
    ("an unknown identity claims hardware",
     "case .unknown: return nil", "case .unknown: return true"),

    # The word for it.
    ("a hardware identity is labelled software",
     'case .hardware: return "hardware"', 'case .hardware: return "software"'),
    ("a software identity is labelled unknown",
     'case .software: return "software"', 'case .software: return "unknown"'),
    ("an unknown identity is labelled software",
     'case .unknown: return "unknown"', 'case .unknown: return "software"'),
    ("an unknown identity is labelled hardware",
     'case .unknown: return "unknown"', 'case .unknown: return "hardware"'),

    # Whether a session proves the size.
    ("a measured software session takes the size",
     "created && self != .software", "created"),
    ("a session is not needed",
     "created && self != .software", "self != .software"),
    ("only software takes the size",
     "created && self != .software", "created && self == .software"),
    ("an unknown identity does not keep the session's answer",
     "created && self != .software", "created && self == .hardware"),
    ("an unknown identity is refused",
     "created && self != .software", "created && self != .unknown"),
    ("no session still takes",
     "created && self != .software", "created || self != .software"),
    ("hardware without a session takes",
     "created && self != .software", "created && self != .software || self == .hardware"),
]

sources = {path: open(os.path.join(ROOT, path)).read() for path in (ENCODER,)}
shutil.rmtree(OUT, ignore_errors=True)
caught = 0
for index, (name, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = sources[ENCODER]
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times")
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    os.makedirs(folder, exist_ok=True)
    open(os.path.join(folder, "EncoderIdentity.swift"), "w").write(source.replace(old, new))
    shutil.copy(os.path.join(HERE, "main.swift"), os.path.join(folder, "main.swift"))
    build = subprocess.run(
        ["swiftc", "-O", os.path.join(folder, "EncoderIdentity.swift"),
         os.path.join(folder, "main.swift"), "-o", os.path.join(folder, "check")],
        capture_output=True, text=True)
    if build.returncode != 0:
        first = build.stderr.strip().splitlines()[0] if build.stderr.strip() else ""
        print(f"DOES NOT COMPILE {label}: {first}")
        continue
    try:
        run = subprocess.run([os.path.join(folder, "check")], capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        caught += 1
        print(f"caught {label}: timed out")
        continue
    failures = [line for line in run.stdout.splitlines() if line.startswith("FAIL")]
    if run.returncode != 0:
        caught += 1
        first = failures[0][6:116] if failures else "no FAIL line"
        print(f"caught {label}: {len(failures)} failing, e.g. {first}")
    else:
        print(f"MISSED {label}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
