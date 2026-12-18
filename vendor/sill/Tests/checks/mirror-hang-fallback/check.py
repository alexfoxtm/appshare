#!/usr/bin/env python3
"""The independent mirror's encoder hang reaches the coordinator's software fallback (issue #164).

An independent Mirror builds its own HEVCEncoder. A hardware hang there ends that mirror
(`lost()`) and must also report the encoder to the coordinator, through the same
`encoderHung` guard the rest of the host uses, so the next stream starts on software.

usage: check.py [ROOT]
"""
import os
import re
import sys

root = sys.argv[1] if len(sys.argv) > 1 else os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "..", ".."))


def source(relative):
    return open(os.path.join(root, "Sources", "SillHost", relative)).read()


capture = source("IndependentMirrorCapture.swift")
coordinator = source("StreamCoordinator.swift")

failures = []
checks = 0


def check(ok, what):
    global checks
    checks += 1
    if not ok:
        failures.append(what)


# 1. IndependentMirrorCapture takes a hang callback carrying the encoder, and its own
#    encoder's watchdog uses it while still retiring the mirror.
init = capture[capture.index("    init(width:"):capture.index("        self.encoder = encoder")]
check(re.search(r"onHung:\s*@escaping\s*\(\s*HEVCEncoder\s*\)\s*->\s*Void", init) is not None,
      "IndependentMirrorCapture.init does not take an onHung(HEVCEncoder) callback")

hung_start = capture.index("encoder.onHung = {")
hung_end = capture.index("encoder.onEncoded = {", hung_start)
hung = capture[hung_start:hung_end]
check(re.search(r"\blost\(\)", hung) is not None,
      "the encoder's onHung no longer ends the independent mirror with lost()")
check(re.search(r"onHung\(\s*encoder\s*\)", hung) is not None,
      "the encoder's onHung does not report its HEVCEncoder to the callback")
check("weak encoder" in hung,
      "the encoder's onHung captures the encoder strongly (a retain cycle)")

# 2. independentPipeline wires that callback to the coordinator's encoderHung on the main actor.
start = coordinator.index("    private func independentPipeline(")
end = coordinator.index("\n    private func ", start + 1)
pipeline = coordinator[start:end]
check("IndependentMirrorCapture(" in pipeline and re.search(r"onHung:\s*\{", pipeline) is not None,
      "independentPipeline does not pass onHung to IndependentMirrorCapture")
check("software: useSoftwareEncoder" in pipeline,
      "independentPipeline does not choose the software encoder for the next mirror")
on_hung = pipeline[pipeline.index("onHung:"):]
check(re.search(r"Task\s*\{\s*@MainActor\s+in", on_hung) is not None,
      "independentPipeline's onHung does not hop to the main actor")
check(re.search(r"encoderHung\(\s*enc\s*\)", on_hung) is not None,
      "independentPipeline's onHung does not reach encoderHung")

# 3. encoderHung still applies the shared fallback guard, which also excludes a software hang.
start = coordinator.index("    private func encoderHung(")
end = coordinator.index("\n    private func ", start + 1)
hung_guard = coordinator[start:end]
guard = "if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {"
check(guard in hung_guard,
      "encoderHung's software-fallback guard changed")
guard_at = hung_guard.find(guard)
fallback_at = hung_guard.find("enterSoftwareFallback(afterHang: true)", guard_at)
check(guard_at >= 0 and fallback_at > guard_at,
      "encoderHung does not enter the software fallback after its guard")

if failures:
    for failure in failures:
        print(f"FAIL: {failure}")
    sys.exit(1)
print(f"independent mirror encoder hangs reach encoderHung's software fallback and still end "
      f"the mirror: {checks} checks passed.")
