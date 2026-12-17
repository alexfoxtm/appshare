"""Extracts the picker's pure rules from Sources/SillMenuBar/ScopedShareWindow.swift
verbatim (PickerRetention, ScopedShareGrants and WindowChoiceLabels), so the check
compiles them without the SwiftUI views around them. Usage: extract.py SRC DST.
"""
import sys

src = open(sys.argv[1]).read()
start = src.index("enum PickerRetention")
end = src.index("private struct ScopedSharePicker")
open(sys.argv[2], "w").write("import Foundation\n\n" + src[start:end])
