"""Compile the shipping Apple method bodies with in-memory UIKit sinks on macOS."""
import re
import sys
from pathlib import Path

ios, out = map(Path, sys.argv[1:])
clipboard = (ios / "StreamClient+Clipboard.swift").read_text()
share = (ios / "ShareExtension/ShareViewController.swift").read_text()
settings = (ios / "HostSettingsPanel.swift").read_text()


def declaration(source, marker):
    start = source.index(marker)
    line = source.rfind("\n", 0, start) + 1
    indent = re.match(r" *", source[line:]).group()
    end = re.search(r"^" + indent + r"\}$", source[start:], re.M)
    if not end:
        raise ValueError(marker)
    return source[line:start + end.end()]


with out.open("w") as target:
    def emit(text):
        print(text, file=target)

    emit("import Foundation\nimport Network\nimport UniformTypeIdentifiers\nimport CoreImage\nimport ImageIO\nimport os")
    keys = (ios / "KeyChords.swift").read_text()
    emit(declaration(keys, "struct KeyModifiers:"))
    emit(declaration(keys, "enum KeyChord {"))
    emit(declaration(clipboard, "struct ClipboardReceipt:"))
    emit("extension StreamClient {")
    for name in ["copySavedPaths", "clipboardReceiptCame", "pasteOnMac"]:
        emit(declaration(clipboard, "func " + name + "("))
    emit("}")
    client = (ios / "StreamClient.swift").read_text()
    observer = (ios / "MacMenuHub.swift").read_text()
    assert "client.attachFileScene(window?.windowScene)" in declaration(observer, "func report()")
    assert "self.syncWholeMacFileScene()" in client[client.index("self.hostFileReceiveOffered = upload"):]
    emit("extension StreamClient {")
    emit(declaration(client, "var sceneInFront:"))
    for name in ["attachFileScene", "detachFileScene", "endFileSceneLifetime", "setFileSceneBackground", "syncWholeMacFileScene",
                 "uploadOwner", "pictureDropOwner", "pairedUploadOwner", "canUpload", "sendSavedPath", "sendUpload",
                 "fileSessionEligible", "canReceiveFile", "readUploadGrant", "applyFileWireList"]:
        emit(declaration(client, "func " + name + "(").replace("private func", "func", 1))
    emit("}")
    assert "let file = stagePNG(image, suggested: suggested," in declaration(share, "func stageOne(")
    emit("enum FixtureStaging {")
    for name in ["class CancelController:", "class NameLedger:", "func isDirectoryOrPackage(", "func copyFile(",
                 "class PNGOutput", "func runFallback(", "func writeImageDirectToPNG(", "func stagePNG(",
                 "func cgImagePropertyOrientation("]:
        emit(declaration(share, name).replace("private ", "", 1))
    for constant in ["fallbackBytes", "fallbackTimeout"]:
        emit(next(line for line in share.splitlines() if "static let " + constant + " " in line or
                  "static let " + constant + ":" in line))
    emit("}")
    emit("extension SettingsRows {")
    emit(declaration(settings, "var devicePart:").replace("@ViewBuilder private var devicePart: some View",
                                                           "@RowBuilder var devicePart: Rows"))
    emit("}")

    coordinator = (ios.parent / "Sources/SillHost/StreamCoordinator.swift").read_text()
    server = (ios.parent / "Sources/SillHost/StreamServer.swift").read_text()
    emit("extension StreamServer {")
    emit(declaration(server, "struct UploadGrant:"))
    emit(next(line for line in server.splitlines() if "func revokeUploadGrant(" in line))
    for name in ["issueUploadGrant", "withUploadGrant", "uploadGrant", "whileUploadAuthorized"]:
        marker = "func " + name + ("<" if name in ["withUploadGrant", "whileUploadAuthorized"] else "(")
        emit(declaration(server, marker))
    emit("}")
    assert "refreshFilesConsent(for: key)" in declaration(coordinator, "func pairingInvalidated(")
    assert "server.closeUploadAdmission()" in declaration(coordinator, "func quitBegins(").splitlines()[1]
    remote = (ios.parent / "Sources/SillHost/RemoteAccess.swift").read_text()
    emit("final class FolderFixture {")
    emit("let store: MemoryIdentityStore? = MemoryIdentityStore(); var fileFolder: String?")
    for prop in ["var onFilesChanged:", "var canChangeFileFolder:"]:
        emit(next(line for line in remote.splitlines() if prop in line))
    emit(declaration(remote, "func setFileFolder("))
    emit(declaration(remote, "func fileFolderUsable("))
    emit("}")
    emit("extension ConsentFixture {")
    emit("func connectFiles() {")
    for prop in ["remote?.canChangeFileFolder =", "remote?.onFilesChanged ="]:
        emit(next(line for line in coordinator.splitlines() if prop in line))
    emit(declaration(coordinator, "server.onUpload ="))
    emit("}")
    for name in ["refreshFilesConsent", "sendFilesList", "refreshUploadGrant", "advertiseUpload",
                 "finishDepartedInput", "buttonHandoffSuccessor", "noteInputHello", "cutOff", "endFileLinks",
                 "filesLockChanged"]:
        emit(declaration(coordinator, "func " + name + "(").replace("private func", "func", 1))
    emit("}")
