"""DeviceAccess mutants (Sources/SillHost/DeviceAccess.swift): each changes the one rule and must
make the device-access check fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
D = "Sources/SillHost/DeviceAccess.swift"
M = [
    ("an unpaired device is allowed", D,
     "static func allows(_ feature: Feature, paired: Bool) -> Bool { paired }",
     "static func allows(_ feature: Feature, paired: Bool) -> Bool { true }"),
    ("a paired device is refused", D,
     "static func allows(_ feature: Feature, paired: Bool) -> Bool { paired }",
     "static func allows(_ feature: Feature, paired: Bool) -> Bool { false }"),
    ("pairing is inverted", D,
     "static func allows(_ feature: Feature, paired: Bool) -> Bool { paired }",
     "static func allows(_ feature: Feature, paired: Bool) -> Bool { !paired }"),
]
sys.exit(0 if module.mutate("device-access", M, sys.argv[1]) else 1)
