# `adaptive-frame-gate`

**Checks:** startup and input bursts, text/browser quiet rates, sustained moderate motion, newest-frame replacement and trailing delivery, effective stream ceiling changes, missing damage, invalid or backwards timestamps, forced recovery delivery and permanently retired timers. Also static text, scrolling, embedded video and mixed quiet-scroll-quiet traces, a per-delivery hold bound of one admission interval, input-boost latency at the input instant, and bounded rate transitions over alternating damage.

**Compiles:** `Sources/SillHost/AdaptiveFrameGate.swift` with Foundation only. The two disposable scenarios use an explicit monotonic clock and frame numbers. ScreenCaptureKit, real app content, encoder behavior and physical-device latency remain integration checks.
