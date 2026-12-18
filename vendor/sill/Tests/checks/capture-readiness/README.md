# `capture-readiness`

**Checks:** CaptureAccessGate and CaptureReadiness (`Sources/SillHost/CaptureReadiness.swift`), the host's one
rule for whether AppShare may capture now, with fake ScreenCaptureKit outcomes and a fake clock: userDeclined
is a refusal, while an empty raw catalog leaves capture unverified; a live `.ready` admits despite a false preflight only while fresh (stale fails
closed); a fresh refusal wins over preflight; preflight true→false revokes and drops the verdict; a probe or
eligible count that lands after an invalidation or a stream refusal is ignored; background timeouts let a ready
age out, background refusals apply at once; what the Mac displays after an answer ages out keeps a ready
verified while preflight is true (issue #210), never a refusal, and goes back to unchecked when preflight is
false; a probe that has not counted eligible windows (requalifyCapture and the background reverify) reads
Access granted and Ready to Share, never No Shareable Window, while only the catalog filter's counted zero
does (issue #211), through the panel's own `StatusPanelReadiness`. No ScreenCaptureKit, TCC, window or device.

**Compiles:** `Sources/SillHost/CaptureReadiness.swift` and `Sources/SillMenuBar/StatusPanelReadiness.swift`
with `main.swift` (`-package-name SillHost`).

    Tests/checks/capture-readiness/run.sh
    Tests/checks/capture-readiness/run.sh --mutants   18 one-line mutants, each must fail it
