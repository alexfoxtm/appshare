# `scoped-slider`

**Checks:** kind 219 (`ScopedSlider`) and the host's native slider adjustment (`ScopedSliderSession`) with a fake Mac
slider. An open reports the Mac's value, bounds, allowed values and cleaned label, the same wherever on the track the
tap landed, and writes nothing; each open names a fresh target that replaces the last. A set writes once and answers the
value read back (a stepped slider's tick, an unevenly spaced value, a coerced 81 → 80); sequential edits each write and
the Mac's own value writes nothing. A replaced target, an out-of-range or off-tick value, a changed scale, a disabled
slider, a refusal just before the write and another scope write nothing. A tap off any slider, on a disabled one or
while the share may not act opens nothing. The wire drops other ops' keys, unordered or out-of-range numbers, bad tokens,
missing keys and long payloads. `--mutants` makes eight one-line changes to the session; each must fail the check.
