"""One-behavior mutants of the design tokens (Sources/StreamProtocol/DesignTokens.swift).

Each mutant changes one token or one rule of the design contract, and the design-tokens check
(main.swift) must fail on every one. usage: mutants.py ROOT   (ROOT is the Sill repository)"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/StreamProtocol/DesignTokens.swift"
M = [
    # The canvas and the v1 names.
    ("the canvas is not OLED black", F,
     "/// Window and screen background (OLED black)\n        public static let canvas: UInt32 = 0x000000",
     "/// Window and screen background (OLED black)\n        public static let canvas: UInt32 = 0x010101"),
    ("the v1 surface stops aliasing its role", F,
     "/// Grouped cards, bars, panels on the canvas\n        public static let surface: UInt32 = 0x202020",
     "/// Grouped cards, bars, panels on the canvas\n        public static let surface: UInt32 = 0x212121"),
    # The scales.
    ("a gray step carries hue", F,
     "public static let s400: UInt32 = 0x9E9E9E", "public static let s400: UInt32 = 0x9E9E9F"),
    ("the gray steps stop darkening", F,
     "public static let s25: UInt32 = 0xFCFCFC", "public static let s25: UInt32 = 0xF0F0F0"),
    ("the brand scale loses its hue", F,
     "public static let s400: UInt32 = 0x2EC4DE", "public static let s400: UInt32 = 0x2E2E2E"),
    # Contrast floors.
    ("the focus ring fades into the surface", F,
     "public static let focus: UInt32 = 0x2EC4DE", "public static let focus: UInt32 = 0x303030"),
    ("the scrim is opaque", F,
     "public static let scrimAlpha: Double = 0.6", "public static let scrimAlpha: Double = 1"),
    # Space, radius and geometry.
    ("the spacing scale skips its largest step", F,
     "public static let xxxl: Double = 48", "public static let xxxl: Double = 40"),
    ("the full radius is not a capsule", F,
     "public static let full: Double = 999", "public static let full: Double = 40"),
    ("the text rail drifts from its columns", F,
     "public static let textRail: Double = 56", "public static let textRail: Double = 60"),
    # Targets and components.
    ("the Mac target shrinks", F,
     "public static let mac: Double = 28", "public static let mac: Double = 24"),
    ("the default button is under the touch target", F,
     "public static let md: Double = 44", "public static let md: Double = 40"),
    ("a pairing code loses a digit", F,
     "public static let count: Int = 6", "public static let count: Int = 5"),
    # Motion and type roles.
    ("the motion order swaps", F,
     "public static let base: Double = 0.2", "public static let base: Double = 0.4"),
    ("the modal scale-in starts at full size", F,
     "public static let scaleIn: Double = 0.96", "public static let scaleIn: Double = 1"),
    ("a type role is renamed", F, "case callout", "case callOut"),
    # Appearances and palettes.
    ("the system appearance ignores a dark system", F,
     "case .system: systemIsDark ? .dark : .light", "case .system: .light"),
    ("the custom canvas is the light one", F,
     "bgCanvas: 0x062A32,\n            bgSurface: 0x0B3A44,", "bgCanvas: 0xFCFCFC,\n            bgSurface: 0x0B3A44,"),
    ("two palettes share their action", F,
     "actionPrimary: 0x155E6E,", "actionPrimary: 0x2EC4DE,"),
]
sys.exit(0 if module.mutate("design-tokens", M, sys.argv[1]) else 1)
