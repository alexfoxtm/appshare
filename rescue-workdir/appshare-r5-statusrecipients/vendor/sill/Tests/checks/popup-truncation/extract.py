"""Extracts production `final class AppShareNativePopUpButton` verbatim from
Sources/SillMenuBar/AppSharePopUp.swift so the check compiles it without the
surrounding SwiftUI adapter (whose ControlSize bridge is ambiguous under a
bare swiftc and is not needed for the truncation). Usage: extract.py SRC DST.
"""
import sys

src = open(sys.argv[1]).read()
start = src.index("final class AppShareNativePopUpButton")
end = src.index("private extension NSControl.ControlSize")
open(sys.argv[2], "w").write("import AppKit\n\n" + src[start:end])
