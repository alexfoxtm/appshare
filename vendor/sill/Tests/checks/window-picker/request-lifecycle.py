"""Run the shipping Apple request methods with a deterministic in-memory picker transport."""
import re
import subprocess
import sys
from pathlib import Path

root, output = map(Path, sys.argv[1:])
source = (root / "iOSClient/StreamClient.swift").read_text()


def declaration(marker):
    start = source.index(marker)
    beginning = source.rfind("\n", 0, start) + 1
    indent = re.match(r" *", source[beginning:]).group()
    end = re.search(r"^" + indent + r"\}$", source[start:], re.M)
    if end is None:
        raise ValueError(marker)
    return source[beginning:start + end.end()].replace("private ", "", 1)


methods = "\n".join(declaration(marker) for marker in [
    "func requestMirrorWindowPreviews()", "var hasReusableMirrorPreviews:",
    "func requestWindowChoices(", "func clearPickerPreviews()", "func clearWindowPickerPages()",
    "func cancelPickerReplyWait()", "func expirePickerReply(", "func armPickerReplyWait(",
    "struct WindowPickerPages {", "func receiveWindowPickerPage(", "func setWindowPicker(",
])
fixture = (Path(__file__).parent / "request-lifecycle.swift").read_text()
generated = output.parent / "request-lifecycle-generated.swift"
generated.write_text(fixture.replace("// PRODUCTION_METHODS", methods))
protocol = root / "Sources/StreamProtocol"
subprocess.run([
    "swiftc", "-parse-as-library", "-package-name", "sill",
    *[str(protocol / name) for name in [
        "Switcher.swift", "StreamMessage.swift", "RemoteIdentity.swift", "Gesture.swift", "ScopedDivider.swift",
    ]], str(generated), "-o", str(output),
], check=True)
subprocess.run([str(output)], check=True)
