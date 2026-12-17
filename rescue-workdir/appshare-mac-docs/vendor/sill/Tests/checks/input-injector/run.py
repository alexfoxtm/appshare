#!/usr/bin/env python3
"""Run the watchdog with captured event posts and no app or pointer lookup.

Usage: python3 run.py SWIFTPM_SCRATCH OUTPUT_DIR [INPUT_INJECTOR_SWIFT]
SWIFTPM_SCRATCH is a debug SillHostCore build made by SwiftPM's Xcode build system.
"""

from pathlib import Path
import platform
import re
import subprocess
import sys


check_dir = Path(__file__).resolve().parent
scratch, output = map(Path, sys.argv[1:3])
source_path = (
    Path(sys.argv[3]) if len(sys.argv) == 4
    else check_dir.parents[2] / "Sources/SillHost/InputInjector.swift"
)
source = source_path.read_text()

substitutions = [
    ("import StreamProtocol", "import StreamProtocol\n@testable import SillHostCore"),
    ("NSWorkspace.shared.frontmostApplication", "Fixture.frontmost"),
    ("event.post(tap: .cghidEventTap)", "Fixture.post(event, nil)"),
    ("event.postToPid(", "Fixture.post(event, "),
    ("CGEvent(source: nil)?.location", "Optional<CGPoint>.some(.zero)"),
]
for original, replacement in substitutions:
    if source.count(original) != 1:
        sys.exit(f"Cannot instrument exactly one occurrence of {original}")
    source = source.replace(original, replacement)

source, replaced = re.subn(
    r"(?ms)^    private func pointerTarget\(at location: CGPoint\) -> NSRunningApplication\? \{.*?^    \}",
    "    private func pointerTarget(at location: CGPoint) -> FixtureTarget? { nil }",
    source,
)
if replaced != 1 or re.search(r"\.post\(tap:|\.postToPid\(|\bCGEventPost\w*\(", source):
    sys.exit("Cannot isolate the platform event and target calls")
source = source.replace("NSRunningApplication", "FixtureTarget")
source = source.replace("if !dryRun { remindAboutAccessibilityIfNeeded() }", "")
source = source.replace("CGEventSource.flagsState(.hidSystemState).rawValue", "lastKeyFlags")

output.mkdir(parents=True, exist_ok=True)
instrumented = output / "InputInjector.swift"
instrumented.write_text(source)
debug = scratch / "debug"
module_maps = scratch / "out/Intermediates.noindex/GeneratedModuleMaps"
module_flags = [
    flag
    for module in ("ApprovalXPC", "MacTerminalBridge", "ScopedKeyboardBridge")
    for flag in ("-Xcc", f"-fmodule-map-file={module_maps / (module + '.modulemap')}")
]
compiler = [
    "swiftc", "-target", f"{platform.machine()}-apple-macosx14.0", "-package-name", "AppShare",
    "-I", str(debug), *module_flags,
]
unmodified = output / "InputInjectorTypecheck.swift"
unmodified.write_text("@testable import SillHostCore\n" + source_path.read_text())
subprocess.run([*compiler, "-typecheck", str(unmodified)], check=True)

binary = output / "quiet-release"
subprocess.run(
    [*compiler, str(instrumented), str(check_dir / "QuietRelease.swift"),
     *map(str, sorted(debug.glob("*.o"))), "-o", str(binary)],
    check=True,
)
sys.exit(subprocess.run([str(binary.resolve())]).returncode)
