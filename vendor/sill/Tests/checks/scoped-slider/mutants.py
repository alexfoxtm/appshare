"""ScopedSliderSession mutants: each must compile and make scoped-slider/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/ScopedSliderSession.swift"
M = [
    ("a replaced target still writes", F, "guard let target, target.token == request.target else", "guard let target else"),
    ("a changed scale still writes", F, "guard live.sameScale(as: target.opened), let value", "guard let value"),
    ("a value between allowed ones is written", F, "return allowed.first { abs($0 - requested) <= tolerance }",
     "return requested"),
    ("the Mac's value is written again", F,
     "        if abs(value - live.value) <= live.tolerance { return reply(.unchanged, live.value) }\n", ""),
    ("no action check right before the write", F,
     "        guard allowsAction() else { return reply(.refused, live.value) }\n        io.write", "        io.write"),
    ("the result reports the request, not the readback", F, "return reply(.set, io.read(target.element)?.value)",
     "return reply(.set, value)"),
    ("a disabled slider is still written", F, "guard allowsAction(), io.stillAdjustable(target.element), let live",
     "guard allowsAction(), let live"),
    ("a thumb hit is taken as the slider", F, 'if roles.count >= 2, roles[0] == "AXValueIndicator", roles[1] == "AXSlider" { return 1 }',
     'if roles.first == "AXValueIndicator" { return 0 }'),
]
module.mutate("scoped-slider", M, sys.argv[1])
