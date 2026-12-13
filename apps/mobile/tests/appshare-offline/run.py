"""Run the independent file and audio fixtures on macOS with local tools."""

import argparse
import hashlib
import os
from pathlib import Path
import select
import shutil
import subprocess as sp

HERE = Path(__file__).resolve().parent
PROTOCOL = """
AddressParser AppShareSurfaces Audio Clipboard ClipboardImage ClipboardPolicy Compatibility
DesignTokens DesktopDisplays EmbeddedPairLink FileChannel FileTransfer FileTransferIO Gesture
HostSettings InlineFieldEdit Input MacDock MacMenu MacTerminal Microphone MicrophonePolicy
MirrorMicrophone MirrorSound OneUsePairCode Pairing PairingPAKE Pen Pointer Remote RemoteIdentity
RemoteTLS SafeText ScopedDivider ScopedFieldEdit ScopedFieldFocus ScopedFieldTap ScopedSelectDrag
ScopedSlider ScreenSignIn ScrollDirection StreamMessage Switcher TextScale UnlockDialog
UploadNames UploadWire Viewport
""".split()
CONTRACT = "Compatibility Switcher StreamMessage FileTransfer UploadWire UploadNames ScopedDivider FileChannel".split()
PICKER = """
fakes/android/content/Content.kt fakes/android/database/Cursor.kt fakes/android/net/Uri.kt
fakes/android/provider/Provider.kt fakes/androidx/activity/result/ActivityResult.kt
fakes/androidx/activity/result/contract/ActivityResultContracts.kt probe/Probe.kt
""".split()


def adjusted(source, old, new):
    text = source.read_text(encoding="utf-8")
    if text.count(old) != 1:
        raise ValueError(f"Unexpected source layout in {source.name}")
    target = Path(source.name)
    target.write_text(text.replace(old, new), encoding="utf-8")
    return target


def relay(client, device, mode):
    middle = ("withdraw silent" if mode == "cancel" else
              "allow offer idle silent use capture emptyState closed endMic end")
    events = f"offers listen {middle} endSound stop done".split()
    pair = []
    try:
        for command, role in [(["./exchange"], "host"), (client, "client")]:
            pair.append(sp.Popen([*command, role, mode, device], stdin=sp.PIPE, stdout=sp.PIPE))
        for i, event in enumerate(events):
            sender, receiver = pair[i % 2], pair[1 - i % 2]
            if not select.select([sender.stdout], [], [], 10)[0]:
                raise TimeoutError(f"{device} {mode} waiting for {event}")
            line = sender.stdout.readline(350)
            if not line.endswith(b"\n") or line.split()[:1] != [event.encode()]:
                raise ValueError(f"{device} {mode} expected {event}")
            if event != "done":
                receiver.stdin.write(line)
                receiver.stdin.flush()
        for process in pair:
            process.stdin.close()
            if process.wait(timeout=10) != 0 or process.stdout.read(1):
                raise RuntimeError(f"{device} {mode} unexpected exit or extra output")
        print("PASS", device, mode, flush=True)
    finally:
        for process in pair:
            if process.poll() is None:
                process.kill()
            process.wait()
            process.stdin.close()
            process.stdout.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mac", type=Path)
    parser.add_argument("mobile", type=Path)
    parser.add_argument("work", type=Path)
    args = parser.parse_args()
    sill = args.mac.resolve(strict=True) / "vendor/sill/Sources"
    modules = args.mobile.resolve(strict=True) / "apps/mobile/modules"
    ios = modules / "appshare-network/ios/FileSelection"
    home = modules / "appshare-home/android/src/main/java/expo/modules/appsharehome"
    mirror = modules / "appshare-mirror"
    android = mirror / "android/src/main/java/expo/modules/appsharemirror"
    kotlinc = shutil.which(os.getenv("KOTLINC", "kotlinc"))
    if not kotlinc:
        parser.error("Set KOTLINC to a local Kotlin compiler executable")
    kotlinc = Path(kotlinc).absolute()
    stdlib = os.getenv("KOTLIN_STDLIB")
    if stdlib:
        stdlib = Path(stdlib).resolve(strict=True)

    os.umask(0o077)
    work = args.work.absolute()
    work.mkdir(mode=0o700, exist_ok=True)
    info = work.lstat()
    if work.is_symlink() or info.st_uid != os.getuid() or info.st_mode & 0o777 != 0o700 or any(work.iterdir()):
        parser.error("WORK must be a fresh, empty, private directory owned by you (0700)")
    os.chdir(work)
    for name in ("tmp", "home", "cache", "root/stager-tmp"):
        Path(name).mkdir(parents=True)
    os.environ.update(HOME=str(work / "home"), CFFIXED_USER_HOME=str(work / "home"),
                      TMPDIR=str(work / "tmp") + "/", CLANG_MODULE_CACHE_PATH=str(work / "cache"),
                      SWIFT_MODULECACHE_PATH=str(work / "cache"))

    def swift(name, *sources):
        print("Building", name, flush=True)
        sp.run(["swiftc", "-swift-version", "5", "-Onone", *sources, "-o", name],
               stdin=sp.DEVNULL, check=True, timeout=300)

    def kotlin(name, main_class, *sources):
        print("Building", name, flush=True)
        jar = name + ".jar"
        runtime = [] if stdlib else ["-include-runtime"]
        sp.run([kotlinc, "-jvm-target", "17", *runtime, "-d", jar, *sources],
               stdin=sp.DEVNULL, check=True, timeout=180)
        if stdlib:
            return ["java", "-cp", jar + os.pathsep + str(stdlib), "expo.modules." + main_class]
        return ["java", "-jar", jar]

    def protocol(names):
        return [sill / "StreamProtocol" / (name + ".swift") for name in names]

    files = HERE / "file-contract-check"
    policy = ios / "AppShareFileSelectionPolicy.swift"
    metadata = kotlin("metadata", "appsharehome.MetadataKt", home / "FileSelection.kt", files / "Metadata.kt")
    line = sp.check_output(metadata, stdin=sp.DEVNULL, timeout=15)
    if line != b"AppShare-check.txt 2147483648 receipt.txt 104857600\n":
        raise ValueError("Unexpected file contract metadata")
    swift("contract", "-package-name", "sill", *protocol(CONTRACT), policy, files / "main.swift")
    sp.run(["./contract"], input=line, check=True, timeout=15)

    picker = kotlin("picker", "appsharehome.ProbeKt", home / "ContentFilePicker.kt", home / "FileSelection.kt",
                    *(HERE / "galaxy-picker-probe" / name for name in PICKER))
    sp.run(picker, stdin=sp.DEVNULL, check=True, timeout=15)
    print("PASS Galaxy picker", flush=True)

    presentation = HERE / "picker-presentation"
    coordinator = adjusted(ios / "AppShareFilePickerCoordinator.swift", "import UIKit", "import Foundation")
    source = ios / "AppShareFileSource.swift"
    swift("presentation", coordinator, policy, source, ios / "AppShareFileSession.swift",
          presentation / "StandIns.swift", presentation / "main.swift")
    sp.run(["./presentation"], stdin=sp.DEVNULL, check=True, timeout=15)

    # Foundation may ignore TMPDIR. Redirect only the production temporary-root expression.
    stager = adjusted(source, "manager.temporaryDirectory",
                      'URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)'
                      '.appendingPathComponent("stager-tmp", isDirectory: true)')
    swift("stage", policy, stager, HERE / "apple-stage-probe/main.swift")
    sp.run(["./stage", work / "root"], stdin=sp.DEVNULL, check=True, timeout=30)

    media = HERE / "integrated-media"
    common = ["-package-name", "sill", "-parse-as-library", *protocol(PROTOCOL)]
    swift("boundary", *common, media / "Boundary.swift")
    sp.run(["./boundary", "corrected"], stdin=sp.DEVNULL, check=True, timeout=15)
    handlers = [adjusted(sill / "SillHost" / name, "import StreamProtocol\n", "")
                for name in ("MirrorMicHandler.swift", "MirrorSoundHandler.swift")]
    swift("exchange", *common, *handlers, mirror / "ios/MirrorPicturePolicy.swift",
          mirror / "ios/MirrorAudioContract.swift", mirror / "ios/MirrorAudioDecision.swift",
          media / "Exchange.swift")

    # Only the grant UUID validators are needed from the Android transport.
    transport = (android / "MirrorTransport.kt").read_bytes()
    if hashlib.sha256(transport).hexdigest() != "3ce5646a627388796b112cdbb5ce1832cc16ee9382edbc21a66f48c930239676":
        raise ValueError("Review the MirrorMirrorGrant companion before changing the transport pin")
    grant = Path("MirrorMirrorGrant.kt")
    grant.write_bytes(b"package expo.modules.appsharemirror\ninternal class MirrorMirrorGrant {\n"
                      + b"".join(transport.splitlines(keepends=True)[167:184]))
    galaxy = kotlin("mobile", "appsharemirror.MobileKt", android / "MirrorAudioBinding.kt",
                    android / "MirrorMicPolicy.kt", android / "MirrorSoundPolicy.kt", grant, media / "Mobile.kt")
    for device in ("iPhone", "iPad", "Galaxy"):
        for mode in ("active", "cancel"):
            relay(galaxy if device == "Galaxy" else ["./exchange"], device, mode)


if __name__ == "__main__":
    main()
