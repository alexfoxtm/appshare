"""Extracts the live share's warning rule from Sources/SillMenuBar/StatusItemController.swift
verbatim (ShareNotice), so the check compiles it without the AppKit menu around it.
Usage: extract.py SRC DST.
"""
import sys

src = open(sys.argv[1]).read()
start = src.index("enum ShareNotice")
end = src.index("static func compactShareActions")
open(sys.argv[2], "w").write("import Foundation\n\n" + src[start:end])
