"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/scoped-audio/mutants/, never the file itself); the scoped-audio check must fail
on every one. Coordinator mutants run the compiled check against one changed copy of
StreamCoordinator.swift in their own folder, since the check reads that source as text.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "scoped-audio"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

PUBLICATION = "Sources/SillHost/ScopedPublication.swift"
RULE = "Sources/SillHost/AudioSourceRule.swift"
AUDIO = "Sources/StreamProtocol/Audio.swift"
MESSAGE = "Sources/StreamProtocol/StreamMessage.swift"
COORDINATOR = "Sources/SillHost/StreamCoordinator.swift"

MUTANTS = [
    # What a Hello must say to play a one-window share's sound.
    ("an old viewer plays app sound", PUBLICATION,
     "        (scopedAudio ?? 0) >= 1 && codecs?.contains(\"aac-eld\") == true",
     "        (scopedAudio ?? 1) >= 1 && codecs?.contains(\"aac-eld\") == true"),
    ("scopedAudio 0 plays app sound", PUBLICATION,
     "        (scopedAudio ?? 0) >= 1 && codecs?.contains(\"aac-eld\") == true",
     "        (scopedAudio ?? 0) >= 0 && codecs?.contains(\"aac-eld\") == true"),
    ("a non-AAC-ELD codec plays app sound", PUBLICATION,
     "        (scopedAudio ?? 0) >= 1 && codecs?.contains(\"aac-eld\") == true",
     "        (scopedAudio ?? 0) >= 1 && codecs != nil"),
    ("a missing codec list plays app sound", PUBLICATION,
     "        (scopedAudio ?? 0) >= 1 && codecs?.contains(\"aac-eld\") == true",
     "        (scopedAudio ?? 0) >= 1 && (codecs?.contains(\"aac-eld\") ?? true)"),

    # Consent: who may listen, and only while that grant says so.
    ("a view-only grant permits kind 204", PUBLICATION,
     "            case .scopedAudioListen: return appAudio",
     "            case .scopedAudioListen: return true"),
    ("the granted app sound refuses kind 204", PUBLICATION,
     "            case .scopedAudioListen: return appAudio",
     "            case .scopedAudioListen: return false"),
    ("another recipient is permitted kind 204", PUBLICATION,
     "            guard recipient == client else { return false }\n",
     "            _ = client\n"),
    ("primary audio plays before listening", PUBLICATION,
     "        case .audio:\n"
     "            return grant.appAudio && grant.generation == generation && listening?.generation == generation",
     "        case .audio:\n"
     "            return grant.appAudio && grant.generation == generation"),

    # One live listen per grant and arm.
    ("a pending grant starts listening", PUBLICATION,
     "                guard live, listening?.subscription != subscription else { return false }",
     "                guard listening?.subscription != subscription else { return false }"),
    ("a repeated listen is accepted", PUBLICATION,
     "                guard live, listening?.subscription != subscription else { return false }",
     "                guard live else { return false }"),
    ("an answer to an earlier grant starts listening", PUBLICATION,
     "            guard let grant = value, grant.appAudio, grant.generation == generation else { return false }",
     "            guard let grant = value, grant.appAudio else { return false }"),
    ("a view-only grant starts listening", PUBLICATION,
     "            guard let grant = value, grant.appAudio, grant.generation == generation else { return false }",
     "            guard let grant = value, grant.generation == generation else { return false }"),
    ("withdrawing another arm stops the sound", PUBLICATION,
     "                guard let now = listening, now.generation == generation, now.subscription == subscription else { return false }",
     "                guard let now = listening, now.generation == generation else { return false }"),
    ("a withdraw leaves the sound playing", PUBLICATION,
     "                guard let now = listening, now.generation == generation, now.subscription == subscription else { return false }\n"
     "                listening = nil",
     "                guard let now = listening, now.generation == generation, now.subscription == subscription else { return false }\n"
     "                _ = now"),
    ("a listen records another arm", PUBLICATION,
     "                listening = (generation, subscription)",
     "                listening = (generation, UUID())"),

    # Revoke and the end of the current publication.
    ("a delayed revoke retires the replacement", PUBLICATION,
     "    func revoke(_ generation: UUID) -> Bool {\n"
     "        lock.withLock {\n"
     "            guard value?.generation == generation else { return false }",
     "    func revoke(_ generation: UUID) -> Bool {\n"
     "        lock.withLock {\n"
     "            guard value != nil else { return false }"),
    ("a revoke leaves the grant live", PUBLICATION,
     "            guard value?.generation == generation else { return false }\n"
     "            value = nil\n"
     "            live = false\n"
     "            listening = nil",
     "            guard value?.generation == generation else { return false }\n"
     "            listening = nil"),
    ("revokeCurrent leaves the grant and its listen", PUBLICATION,
     "            value = nil\n"
     "            live = false\n"
     "            listening = nil\n"
     "            captureEpoch = nil\n"
     "            captureInterrupted = true\n"
     "            mirrorInput = nil\n"
     "            independentMirrors = [:]",
     "            captureEpoch = nil\n"
     "            captureInterrupted = true\n"
     "            mirrorInput = nil\n"
     "            independentMirrors = [:]"),

    # Mirror audio approval belongs to one live capture and its approved arms.
    ("a mirror approval before the capture is live takes", PUBLICATION,
     "            guard live, value?.mirrorDisplay != nil, value?.generation == generation, captureEpoch == epoch else { return false }",
     "            guard value?.mirrorDisplay != nil, value?.generation == generation, captureEpoch == epoch else { return false }"),
    ("a mirror approval acts on another capture", PUBLICATION,
     "            guard live, value?.mirrorDisplay != nil, value?.generation == generation, captureEpoch == epoch else { return false }",
     "            guard live, value?.mirrorDisplay != nil, value?.generation == generation else { return false }"),
    ("a mirror approval acts on an ordinary grant", PUBLICATION,
     "            guard live, value?.mirrorDisplay != nil, value?.generation == generation, captureEpoch == epoch else { return false }",
     "            guard live, value?.generation == generation, captureEpoch == epoch else { return false }"),
    ("a late mirror answer crosses generations", PUBLICATION,
     "            guard live, value?.mirrorDisplay != nil, value?.generation == generation, captureEpoch == epoch else { return false }",
     "            guard live, value?.mirrorDisplay != nil, captureEpoch == epoch else { return false }"),
    ("a mirror microphone approval with no request arms", PUBLICATION,
     "            if mic {\n"
     "                value?.microphone = request != nil\n"
     "                value?.mirrorMic = request\n"
     "            } else {",
     "            if mic {\n"
     "                value?.microphone = true\n"
     "                value?.mirrorMic = request ?? \"\"\n"
     "            } else {"),
    ("a mirror microphone approval never arms", PUBLICATION,
     "                value?.microphone = request != nil",
     "                value?.microphone = false"),
    ("a mirror microphone approval forgets its arm", PUBLICATION,
     "                value?.mirrorMic = request",
     "                value?.mirrorMic = nil"),
    ("ending mirror sound keeps the listen", PUBLICATION,
     "            } else {\n"
     "                listening = nil\n"
     "                value?.appAudio = request != nil\n"
     "                value?.mirrorSound = request\n"
     "            }",
     "            } else {\n"
     "                value?.appAudio = request != nil\n"
     "                value?.mirrorSound = request\n"
     "            }"),
    ("ending mirror sound keeps the app sound grant", PUBLICATION,
     "            } else {\n"
     "                listening = nil\n"
     "                value?.appAudio = request != nil\n"
     "                value?.mirrorSound = request\n"
     "            }",
     "            } else {\n"
     "                listening = nil\n"
     "                value?.appAudio = true\n"
     "                value?.mirrorSound = request\n"
     "            }"),
    ("a mirror sound approval forgets its arm", PUBLICATION,
     "                value?.mirrorSound = request",
     "                value?.mirrorSound = nil"),
    ("a mirror accepts an unapproved subscription", PUBLICATION,
     "            if let request = grant.mirrorSound, request != subscription.uuidString.lowercased() { return false }\n",
     "            _ = grant.mirrorSound\n"),
    ("a mirror listens without an approved sound", PUBLICATION,
     "            if grant.mirrorDisplay != nil, grant.mirrorSound == nil { return false }\n",
     "            _ = grant.mirrorDisplay\n"),
    ("a mirror permits kind 204 without app sound", PUBLICATION,
     "                return kind == .keyframeRequest || (appAudio && kind == .scopedAudioListen)\n"
     "                    || (kind == .microphone && microphone && mirrorMic != nil)",
     "                return kind == .keyframeRequest || kind == .scopedAudioListen\n"
     "                    || (kind == .microphone && microphone && mirrorMic != nil)"),
    ("a mirror permits the microphone without an approved arm", PUBLICATION,
     "                    || (kind == .microphone && microphone && mirrorMic != nil)",
     "                    || (kind == .microphone && microphone)"),
    ("a mirror plays audio before listening", PUBLICATION,
     "            if kind == .audio { return grant.appAudio && grant.generation == generation && listening?.generation == generation }",
     "            if kind == .audio { return grant.appAudio && grant.generation == generation }"),
    ("a mirror input arm is not scoped", PUBLICATION,
     "            mirrorInput = enabled ? UUID().uuidString.lowercased() : nil",
     "            mirrorInput = nil"),

    # The pipeline's key: another app, display, grant or arm is another source.
    ("another arm is the same source", RULE,
     "            return p == q && d1 == d2 && g == h && s == t",
     "            return p == q && d1 == d2 && g == h"),
    ("another grant is the same source", RULE,
     "            return p == q && d1 == d2 && g == h && s == t",
     "            return p == q && d1 == d2 && s == t"),
    ("another process is the same source", RULE,
     "            return p == q && d1 == d2 && g == h && s == t",
     "            return d1 == d2 && g == h && s == t"),
    ("another display is the same source", RULE,
     "            return p == q && d1 == d2 && g == h && s == t",
     "            return p == q && g == h && s == t"),
    ("the app name is part of the source", RULE,
     "        case (.scopedApp(let p, let d1, _, let g, let s), .scopedApp(let q, let d2, _, let h, let t)):\n"
     "            return p == q && d1 == d2 && g == h && s == t",
     "        case (.scopedApp(let p, let d1, let n1, let g, let s), .scopedApp(let q, let d2, let n2, let h, let t)):\n"
     "            return p == q && d1 == d2 && n1 == n2 && g == h && s == t"),
    ("a different wanted source keeps running", RULE,
     "        guard wanted == current, phase != .idle else { return .start }",
     "        guard phase != .idle else { return .start }"),
    ("the same running source restarts", RULE,
     "        case .starting, .running: return .keep",
     "        case .starting, .running: return .start"),

    # The new wire fields and the capability numbers.
    ("scoped generation 2", AUDIO,
     "    public static let scopedGeneration = 1",
     "    public static let scopedGeneration = 2"),
    ("devices advertise another codec", AUDIO,
     "    public static let devicePlays = [aacELD]",
     "    public static let devicePlays = [\"pcm\"]"),
    ("kind 204 renumbered", MESSAGE,
     "    case scopedAudioListen = 204 ",
     "    case scopedAudioListen = 250 "),
    ("keyframe request renumbered", MESSAGE,
     "    case keyframeRequest = 44 ",
     "    case keyframeRequest = 249 "),
    ("the format's grant and subscription keys swap", AUDIO,
     "public struct AudioFormat: Codable, Hashable, Sendable {\n"
     "    /// `AudioCodec.aacELD` in this step. A device that does not play it ignores the sound.",
     "public struct AudioFormat: Codable, Hashable, Sendable {\n"
     "    enum CodingKeys: String, CodingKey {\n"
     "        case codec, sampleRate, channels, framesPerPacket, primingFrames, bitrate, epoch, cookie, source, app\n"
     "        case grant = \"subscription\", subscription = \"grant\"\n"
     "    }\n"
     "    /// `AudioCodec.aacELD` in this step. A device that does not play it ignores the sound."),
    ("a listen without a subscription decodes", AUDIO,
     "    public var subscription: String\n"
     "    /// A host reads no longer payload.",
     "    public var subscription: String? = nil\n"
     "    /// A host reads no longer payload."),

    # Full Mirror Stop's ordering and cleanup, read from StreamCoordinator.swift.
    ("Full Stop restores the display before the stop finishes", COORDINATOR,
     "        defer { restoreDesktop(for: id, retiring: matched) }",
     "        restoreDesktop(for: id, retiring: matched)"),
    ("Full Stop retires the display with the Mirror", COORDINATOR,
     "        retireMirrorControl(capture: mirror, keepDesktop: true)",
     "        retireMirrorControl(capture: mirror, keepDesktop: false)"),
    ("Full Stop stops the primary stream", COORDINATOR,
     "        let matched = matchingDisplays.removeValue(forKey: id)\n"
     "        defer { restoreDesktop(for: id, retiring: matched) }",
     "        let matched = matchingDisplays.removeValue(forKey: id)\n"
     "        matched?.stop()\n"
     "        defer { restoreDesktop(for: id, retiring: matched) }"),
    ("Full Stop leaves the phone microphone routing", COORDINATOR,
     "        mirrorAudio = nil\n"
     "        mirrorAudioRequests.removeAll()\n"
     "        if mirrorMicApp != nil || phoneMicrophoneSession != nil { clearMirrorMic(mirror.recipient) }\n"
     "        mirrorAudioPrompt?.resolve(false)",
     "        mirrorAudio = nil\n"
     "        mirrorAudioRequests.removeAll()\n"
     "        mirrorAudioPrompt?.resolve(false)"),
    ("Full Stop clears the microphone after dismissing the prompt", COORDINATOR,
     "        if mirrorMicApp != nil || phoneMicrophoneSession != nil { clearMirrorMic(mirror.recipient) }\n"
     "        mirrorAudioPrompt?.resolve(false)",
     "        mirrorAudioPrompt?.resolve(false)\n"
     "        if mirrorMicApp != nil || phoneMicrophoneSession != nil { clearMirrorMic(mirror.recipient) }"),
    ("Full Stop fences the grant after clearing the microphone", COORDINATOR,
     "        publication.revoke(mirror.generation)\n"
     "        retireMirrorControl(capture: mirror, keepDesktop: true)\n"
     "        publication.removeIndependentMirror(id, generation: mirror.generation)\n"
     "        mirrorAudio = nil\n"
     "        mirrorAudioRequests.removeAll()\n"
     "        if mirrorMicApp != nil || phoneMicrophoneSession != nil { clearMirrorMic(mirror.recipient) }\n"
     "        mirrorAudioPrompt?.resolve(false)",
     "        retireMirrorControl(capture: mirror, keepDesktop: true)\n"
     "        publication.removeIndependentMirror(id, generation: mirror.generation)\n"
     "        mirrorAudio = nil\n"
     "        mirrorAudioRequests.removeAll()\n"
     "        if mirrorMicApp != nil || phoneMicrophoneSession != nil { clearMirrorMic(mirror.recipient) }\n"
     "        mirrorAudioPrompt?.resolve(false)\n"
     "        publication.revoke(mirror.generation)"),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300)
    return ran.returncode, ran.stdout + ran.stderr


if __name__ == "__main__":
    caught = 0
    base = None

    def base_check():
        global base
        if base is None:
            folder = os.path.join(OUT, "base")
            shutil.rmtree(folder, ignore_errors=True)
            os.makedirs(folder, exist_ok=True)
            base = os.path.join(folder, "check")
            ok, log = module.build(CHECK, ROOT, base)
            if not ok:
                raise SystemExit(f"the unmutated check does not compile: {log[:400]}")
        return base

    for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
        label = f"m{index:02d} {name}"
        source = open(os.path.join(ROOT, rel)).read()
        if source.count(old) != 1:
            print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
            continue
        folder = os.path.join(OUT, f"m{index:02d}")
        shutil.rmtree(folder, ignore_errors=True)
        os.makedirs(folder, exist_ok=True)
        mutated = source.replace(old, new)
        if rel == COORDINATOR:
            target = os.path.join(folder, rel)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            open(target, "w").write(mutated)
            status, output = run_in(base_check(), folder)
        else:
            exe = os.path.join(folder, "check")
            ok, log = module.build(CHECK, ROOT, exe, {rel: mutated})
            if not ok:
                print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
                continue
            status, output = run_in(exe, ROOT)
        failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
        hit = status != 0
        caught += hit
        crash = f" (crashed: exit {status})" if status < 0 else ""
        print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
              f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
    print(f"{caught} of {len(MUTANTS)} mutants caught")
    sys.exit(0 if caught == len(MUTANTS) else 1)
