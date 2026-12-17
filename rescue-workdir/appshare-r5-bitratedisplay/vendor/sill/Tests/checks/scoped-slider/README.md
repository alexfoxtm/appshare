# `scoped-slider`

**Checks:** kind 219 (`ScopedSlider`) and the host's native slider adjustment (`ScopedSliderSession`) with a fake Mac
slider. An open reports the Mac's value, bounds, allowed values and cleaned label, the same wherever on the track the
tap landed, and writes nothing; each open names a fresh target that replaces the last. A set writes once and answers the
value read back (a stepped slider's tick, an unevenly spaced value, a coerced 81 → 80); sequential edits each write and
the Mac's own value writes nothing; a continuous slider keeps its tolerance, while listed values (even `0` and `1e-8` on
a 0…100 range, decoded from Kotlin's `1.0E-8`) are matched exactly. A replaced target, an out-of-range or off-tick
value, a changed scale, a disabled slider, an element renamed for another control (`AXIdentifier`), one moved out of the
window during the value read, during the last identifier read before the setter, or during the last grant check's
live-bounds lookup (which now runs before that last proof of the control), a retired target (pause), a refusal just
before the write and another scope write nothing. A write Accessibility refuses is `refused`; one it cannot read back, or whose element became another control
during the readback, is `set` without a value; each retires the target. A repeated edit, even after other edits, is not answered or written again. A tap off any slider, on a disabled one or
while the share may not act opens nothing. The wire drops other ops' keys, unordered or out-of-range numbers, bad tokens,
missing keys and long payloads. `--mutants` makes sixteen one-line changes to the session; each must fail the check.

**Compiles:** `Sources/SillHost/ScopedSliderSession.swift` and the StreamProtocol sources listed in `module.txt`, together with this directory’s `main.swift`.
