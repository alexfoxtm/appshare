"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/mirror-spectator/mutants/, never the file itself); the mirror-spectator check
must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "mirror-spectator"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

PUBLICATION = "Sources/SillHost/ScopedPublication.swift"

ALLOWS_INDEPENDENT = (
    "                return generation == mirror.generation && "
    "(kind == .frame || kind == .parameterSets || kind == .windowList)\n"
)
ALLOWS_MIRROR = (
    "            return live && epoch != nil && captureEpoch == epoch && value?.generation == generation\n"
    "                && value?.mirrorDisplay == display && value?.recipient == recipient\n"
)
PROMOTE = (
    "            guard let mirror = independentMirrors[id], value == nil,\n"
    "                  mirror.generation == grant.generation, mirror.epoch == epoch,\n"
    "                  mirror.display == grant.mirrorDisplay else { return false }\n"
    "            value = grant\n"
    "            live = true\n"
    "            captureEpoch = epoch\n"
    "            captureInterrupted = false\n"
    "            mirrorInput = nil\n"
)

MUTANTS = [
    # Who may be an independent viewer, and which generation and epoch it owns.
    ("the owner's slot is registered as an independent viewer", PUBLICATION,
     "            guard value?.recipient != id, value?.generation != generation, captureEpoch != epoch,\n",
     "            guard value?.generation != generation, captureEpoch != epoch,\n"),
    ("the owner's generation is reused by a viewer", PUBLICATION,
     "            guard value?.recipient != id, value?.generation != generation, captureEpoch != epoch,\n",
     "            guard value?.recipient != id, captureEpoch != epoch,\n"),
    ("the owner's epoch is reused by a viewer", PUBLICATION,
     "            guard value?.recipient != id, value?.generation != generation, captureEpoch != epoch,\n",
     "            guard value?.recipient != id, value?.generation != generation,\n"),
    ("a viewer registers twice", PUBLICATION,
     "                  independentMirrors[id] == nil,\n"
     "                  !independentMirrors.values.contains(where: { $0.generation == generation || $0.epoch == epoch })\n",
     "                  !independentMirrors.values.contains(where: { $0.generation == generation || $0.epoch == epoch })\n"),
    ("two viewers share a generation", PUBLICATION,
     "!independentMirrors.values.contains(where: { $0.generation == generation || $0.epoch == epoch })",
     "!independentMirrors.values.contains(where: { $0.epoch == epoch })"),
    ("two viewers share an epoch", PUBLICATION,
     "!independentMirrors.values.contains(where: { $0.generation == generation || $0.epoch == epoch })",
     "!independentMirrors.values.contains(where: { $0.generation == generation })"),
    ("the viewer's display is stored one higher", PUBLICATION,
     "            independentMirrors[id] = IndependentMirror(display: display, generation: generation, epoch: epoch)\n",
     "            independentMirrors[id] = IndependentMirror(display: display + 1, generation: generation, epoch: epoch)\n"),
    ("the viewer's generation and epoch are swapped", PUBLICATION,
     "            independentMirrors[id] = IndependentMirror(display: display, generation: generation, epoch: epoch)\n",
     "            independentMirrors[id] = IndependentMirror(display: display, generation: epoch, epoch: generation)\n"),
    ("a failed registration still reports success", PUBLICATION,
     "            independentMirrors[id] = IndependentMirror(display: display, generation: generation, epoch: epoch)\n"
     "            return true\n",
     "            independentMirrors[id] = IndependentMirror(display: display, generation: generation, epoch: epoch)\n"
     "            return false\n"),

    # What an independent viewer may receive.
    ("an unstamped viewer kind is accepted", PUBLICATION, ALLOWS_INDEPENDENT,
     "                return kind == .frame || kind == .parameterSets || kind == .windowList\n"),
    ("every kind reaches a spectator", PUBLICATION, ALLOWS_INDEPENDENT,
     "                return true\n"),
    ("a viewer misses its parameter sets", PUBLICATION, ALLOWS_INDEPENDENT,
     "                return generation == mirror.generation && (kind == .frame || kind == .windowList)\n"),
    ("a viewer misses its window list", PUBLICATION, ALLOWS_INDEPENDENT,
     "                return generation == mirror.generation && (kind == .frame || kind == .parameterSets)\n"),
    ("a viewer misses its frames", PUBLICATION, ALLOWS_INDEPENDENT,
     "                return generation == mirror.generation && (kind == .parameterSets || kind == .windowList)\n"),
    ("a settings change reaches a spectator", PUBLICATION, ALLOWS_INDEPENDENT,
     "                return generation == mirror.generation && "
     "(kind == .frame || kind == .parameterSets || kind == .windowList || kind == .changeSettings)\n"),
    ("a non-recipient shares the primary grant", PUBLICATION,
     "            guard live, let grant = value, grant.recipient == recipient else { return false }\n",
     "            guard live, let grant = value else { return false }\n"),

    # What allowsMirror accepts for viewers and the owner capture.
    ("a viewer's display does not have to match", PUBLICATION,
     "                return mirror.display == display && mirror.generation == generation && mirror.epoch == epoch\n",
     "                return mirror.generation == generation && mirror.epoch == epoch\n"),
    ("a viewer's generation does not have to match", PUBLICATION,
     "                return mirror.display == display && mirror.generation == generation && mirror.epoch == epoch\n",
     "                return mirror.display == display && mirror.epoch == epoch\n"),
    ("a viewer's epoch does not have to match", PUBLICATION,
     "                return mirror.display == display && mirror.generation == generation && mirror.epoch == epoch\n",
     "                return mirror.display == display && mirror.generation == generation\n"),
    ("the owner capture ignores its recipient", PUBLICATION, ALLOWS_MIRROR,
     "            return live && epoch != nil && captureEpoch == epoch && value?.generation == generation\n"
     "                && value?.mirrorDisplay == display\n"),
    ("the owner capture ignores its display", PUBLICATION, ALLOWS_MIRROR,
     "            return live && epoch != nil && captureEpoch == epoch && value?.generation == generation\n"
     "                && value?.recipient == recipient\n"),
    ("the owner capture ignores its generation", PUBLICATION, ALLOWS_MIRROR,
     "            return live && epoch != nil && captureEpoch == epoch\n"
     "                && value?.mirrorDisplay == display && value?.recipient == recipient\n"),
    ("the owner capture ignores its capture epoch", PUBLICATION, ALLOWS_MIRROR,
     "            return live && epoch != nil\n"
     "                && value?.generation == generation && value?.mirrorDisplay == display && value?.recipient == recipient\n"),
    ("the owner capture is live before activation", PUBLICATION, ALLOWS_MIRROR,
     "            return epoch != nil && captureEpoch == epoch && value?.generation == generation\n"
     "                && value?.mirrorDisplay == display && value?.recipient == recipient\n"),

    # Leaving an independent viewer.
    ("a stale generation removes its replacement", PUBLICATION,
     "            guard generation == nil || independentMirrors[id]?.generation == generation else { return }\n",
     "            guard generation == nil || independentMirrors[id] != nil else { return }\n"),
    ("removing a viewer clears the owner's grant", PUBLICATION,
     "            if let removed = independentMirrors[id], value?.generation == removed.generation, value?.recipient == id {\n",
     "            if let removed = independentMirrors[id] {\n"),
    ("a promoted viewer's grant outlives its departure", PUBLICATION,
     "            if let removed = independentMirrors[id], value?.generation == removed.generation, value?.recipient == id {\n",
     "            if let removed = independentMirrors[id], value?.generation == removed.generation, value?.recipient == id, value == nil {\n"),
    ("a departed viewer stays registered", PUBLICATION,
     "            }\n"
     "            independentMirrors[id] = nil\n"
     "        }\n",
     "            }\n"
     "            independentMirrors[id] = independentMirrors[id]\n"
     "        }\n"),

    # Promotion of the viewer that was still mirroring.
    ("promotion ignores the grant's generation", PUBLICATION, PROMOTE,
     PROMOTE.replace("mirror.generation == grant.generation, mirror.epoch == epoch,",
                     "mirror.epoch == epoch,")),
    ("promotion ignores the grant's display", PUBLICATION, PROMOTE,
     PROMOTE.replace("mirror.display == grant.mirrorDisplay else",
                     "mirror.display == mirror.display else")),
    ("promotion ignores the epoch", PUBLICATION, PROMOTE,
     PROMOTE.replace("mirror.generation == grant.generation, mirror.epoch == epoch,",
                     "mirror.generation == grant.generation, mirror.epoch == mirror.epoch,")),
    ("a live owner is displaced by promotion", PUBLICATION, PROMOTE,
     PROMOTE.replace("guard let mirror = independentMirrors[id], value == nil,",
                     "guard let mirror = independentMirrors[id],")),
    ("promotion does not bind the waiting epoch", PUBLICATION, PROMOTE,
     PROMOTE.replace("            captureEpoch = epoch\n", "            captureEpoch = nil\n")),
    ("promotion leaves the publication not live", PUBLICATION, PROMOTE,
     PROMOTE.replace("            live = true\n", "            live = false\n")),

    # What a promoted viewer is and what it receives.
    ("a normal owner is marked promoted", PUBLICATION,
     "        lock.withLock { independentMirrors[id] != nil && value?.recipient == id }\n",
     "        lock.withLock { value?.recipient == id }\n"),
    ("a spectator is never promoted", PUBLICATION,
     "        lock.withLock { independentMirrors[id] != nil && value?.recipient == id }\n",
     "        lock.withLock { false }\n"),
    ("every generation belongs to the viewer", PUBLICATION,
     "        return generation == nil || mirror.generation == generation\n",
     "        return true\n"),
    ("a promoted viewer's grant carries every kind", PUBLICATION,
     "            if kind == .hostSettings { return grant.generation == generation }\n"
     "            return grant.generation == generation && (kind == .frame || kind == .parameterSets || kind == .windowList)\n",
     "            if kind == .hostSettings { return grant.generation == generation }\n"
     "            return grant.generation == generation\n"),
    ("a promoted viewer holds focus without minted input", PUBLICATION,
     "            if kind == .scopedFieldFocus { return grant.generation == generation && mirrorInput != nil }\n",
     "            if kind == .scopedFieldFocus { return grant.generation == generation }\n"),
    ("a promoted viewer gets audio without approval", PUBLICATION,
     "            if kind == .audio { return grant.appAudio && grant.generation == generation && listening?.generation == generation }\n",
     "            if kind == .audio { return grant.generation == generation }\n"),

    # Minting and reading a Mirror input scope.
    ("a new input scope repeats the old value", PUBLICATION,
     "            mirrorInput = enabled ? UUID().uuidString.lowercased() : nil\n",
     "            mirrorInput = enabled ? \"mirror-input\" : nil\n"),
    ("the old epoch mints input", PUBLICATION,
     "            guard live, captureEpoch == epoch, value?.generation == generation,\n",
     "            guard live, value?.generation == generation,\n"),
    ("another generation mints input", PUBLICATION,
     "            guard live, captureEpoch == epoch, value?.generation == generation,\n",
     "            guard live, captureEpoch == epoch,\n"),
    ("a scope is read for another generation", PUBLICATION,
     "            guard live, value?.generation == generation, value?.recipient == recipient else { return nil }\n",
     "            guard live, value?.recipient == recipient else { return nil }\n"),

    # Replacing, revoking and Global Stop.
    ("a new owner publication drops every viewer", PUBLICATION,
     "            independentMirrors[grant.recipient] = nil\n",
     "            independentMirrors = [:]\n"),
    ("a departing owner drops its viewers", PUBLICATION,
     "            guard value?.generation == generation else { return false }\n"
     "            value = nil\n",
     "            guard value?.generation == generation else { return false }\n"
     "            value = nil\n"
     "            independentMirrors = [:]\n"),
    ("another generation revokes the owner", PUBLICATION,
     "    func revoke(_ generation: UUID) -> Bool {\n"
     "        lock.withLock {\n"
     "            guard value?.generation == generation else { return false }\n",
     "    func revoke(_ generation: UUID) -> Bool {\n"
     "        lock.withLock {\n"
     "            guard value != nil else { return false }\n"),
    ("Global Stop leaves the viewer captures", PUBLICATION,
     "            mirrorInput = nil\n"
     "            independentMirrors = [:]\n",
     "            mirrorInput = nil\n"),
    ("Global Stop keeps the retired grant", PUBLICATION,
     "            value = nil\n"
     "            live = false\n"
     "            listening = nil\n"
     "            captureEpoch = nil\n"
     "            captureInterrupted = true\n"
     "            mirrorInput = nil\n"
     "            independentMirrors = [:]\n",
     "            live = false\n"
     "            listening = nil\n"
     "            captureEpoch = nil\n"
     "            captureInterrupted = true\n"
     "            mirrorInput = nil\n"
     "            independentMirrors = [:]\n"),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300)
    return ran.returncode, ran.stdout + ran.stderr


caught = 0
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, rel)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    exe = os.path.join(folder, "check")
    ok, log = module.build(CHECK, ROOT, exe, {rel: source.replace(old, new)})
    if not ok:
        print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
        continue
    status, output = run_in(exe, folder)
    failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
    hit = status != 0
    caught += hit
    crash = f" (crashed: exit {status})" if status < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
