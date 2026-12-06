"""ScopedSliderSession mutants: each must compile and make scoped-slider/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/ScopedSliderSession.swift"
M = [
    ("a replaced target still writes", F, "guard let target, target.token == request.target else", "guard let target else"),
    ("a changed scale still writes", F, "scale.map(numbers.sameScale) ?? true, current(element, identity)",
     "current(element, identity)"),
    ("a value between allowed ones is written", F, "if let allowed { return allowed.first { $0 == requested } }",
     "if allowed != nil { return requested }"),
    ("listed values compared with the continuous tolerance", F,
     "allowed == nil ? abs(requested - value) <= tolerance : requested == value", "abs(requested - value) <= tolerance"),
    ("the Mac's value is written again", F,
     "        if live.holds(value) { return reply(.unchanged, live.value) }\n", ""),
    ("no action check right before the write", F,
     "guard allowsAction(), current(target.element, target.identity) else { return retire(.refused) }",
     "guard current(target.element, target.identity) else { return retire(.refused) }"),
    ("no control check after the reads", F,
     "guard allowsAction(), current(target.element, target.identity) else { return retire(.refused) }",
     "guard allowsAction() else { return retire(.refused) }"),
    ("the control is proved before the blocking grant check", F,
     "guard allowsAction(), current(target.element, target.identity) else { return retire(.refused) }",
     "guard current(target.element, target.identity), allowsAction() else { return retire(.refused) }"),
    ("the identity is not compared", F, "io.identity(element) == identity && io.stillAdjustable(element)",
     "io.stillAdjustable(element)"),
    ("the window is proved before the identity is read", F, "io.identity(element) == identity && io.stillAdjustable(element)",
     "io.stillAdjustable(element) && io.identity(element) == identity"),
    ("the numbers are not rechecked after they are read", F,
     "scale.map(numbers.sameScale) ?? true, current(element, identity) else", "scale.map(numbers.sameScale) ?? true else"),
    ("a failed write is reported as set", F, "        guard io.write(target.element, value) else { return retire(.refused) }",
     "        _ = io.write(target.element, value)"),
    ("an unreadable result keeps the target", F,
     "scale: target.opened) else { return retire(.set) }", "scale: target.opened) else { return reply(.set, nil) }"),
    ("the result reports the request, not the readback", F, "return reply(.set, after.value)", "return reply(.set, value)"),
    ("a repeated edit is written again", F, "let requested = request.value,\n              edits.insert(edit).inserted else",
     "let requested = request.value else"),
    ("a thumb hit is taken as the slider", F, 'if roles.count >= 2, roles[0] == "AXValueIndicator", roles[1] == "AXSlider" { return 1 }',
     'if roles.first == "AXValueIndicator" { return 0 }'),
]
module.mutate("scoped-slider", M, sys.argv[1])
