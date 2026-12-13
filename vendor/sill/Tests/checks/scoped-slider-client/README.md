# `scoped-slider-client`

**Checks:** the device's side of AppShare's native slider in App Windows (kind 219, `ScopedSlider`): a paired list
with `scopedFieldTap` and a valid `fieldTapScope` on a shared window tags releases, and `scopedSlider` beside it makes
kind 219 live; an `open` is taken only as the answer to the latest tagged release on that scope and route, once, with
its value inside its bounds; a touch on the native control sends only when it lifts somewhere other than where it
started (touching the thumb, or dragging away and back, sends nothing), and a cancelled drag, or a lift that sent
nothing, goes back to the adjustment's latest value (the set in flight's, or a readback that came while the finger was
down) and sends nothing; a set the link would not take is not left pending, says so, and the same value can be released
again; a lift sends one `set` only when the value
differs from the set in flight, or from what the Mac holds when none is, so a second drag back to the Mac's first
value before any result is still sent; continuous values move on a step that fits the range and uneven allowed values
sit at even positions and are matched exactly (0 and 1e-8 on 0…100 stay apart); only the latest set's `result`
applies, with the Mac's readback; a refusal names only a value the Mac read back, and a refusal or set without a
readback is unconfirmed;
both retire the adjustment, after which nothing is sent or retried, and that receipt replaces an earlier note that the
link would not take a later release; readouts keep the Mac's precision (25.4, 0.002);
a newer release, a new scope or route, or closing ends it, after which nothing is sent or applied.

**Compiles:** `iOSClient/ScopedSliderModel.swift` with `Sources/StreamProtocol`.
