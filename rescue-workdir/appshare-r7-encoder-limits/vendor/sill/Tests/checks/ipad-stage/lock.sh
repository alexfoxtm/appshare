#!/bin/bash
# The lock in scripts/stage-ipad-app.sh: a stable directory that is never renamed or removed, an
# owner record published atomically, and a takeover re-checked under a claim. A throwaway git
# repository and temporary --out folders with a fake build, verifier, toolchain and process
# observer (APPSHARE_STAGE_PS) only: never xcodebuild, the real ios-developer folder or its lock.
# An owner that is live, unknown, unreadable, of another user, or observed to fail keeps the lock;
# a provably dead one, or a v2 lock with no owner, is taken over exactly once; a pid reused during
# the takeover is not stolen; a legacy marker is never guessed dead, only --take-lock and only
# when its owner is provably gone transitions it; and a run that cannot acquire the lock keeps
# the stored IPA and stamp.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
repo_root="$(cd "$root/../.." && pwd)"
failures=0 checks=0
check() {   # check DESCRIPTION COMMAND...
    local what="$1"; shift
    checks=$((checks + 1))
    if ! "$@"; then failures=$((failures + 1)); echo "FAIL: $what"; fi
}
same() { [ "$1" = "$2" ] || { echo "  expected '$2', got '$1'"; return 1; }; }

t="$(mktemp -d "${TMPDIR:-/tmp}/ipad-stage-lock.XXXXXX")"
pids=()
reap() {
    local p
    if [ "${#pids[@]}" -gt 0 ]; then
        for p in "${pids[@]}"; do kill -TERM "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done
    fi
    rm -rf "$t"
}
trap reap EXIT

# A throwaway repo with the script and its inputs, as the ipad-stage run.sh makes one.
repo="$t/repo"
mkdir -p "$repo/scripts" "$repo/docs"
cp "$repo_root/scripts/stage-ipad-app.sh" "$repo/scripts/"
while IFS= read -r input; do
    case "$input" in
        scripts/stage-ipad-app.sh) ;;
        scripts/next-build-number.py|scripts/check-product-artifacts.py) cp "$repo_root/$input" "$repo/$input" ;;
        VERSION) echo 0.6.2 > "$repo/VERSION" ;;
        *.swift|*/LICENSE) mkdir -p "$repo/$(dirname "$input")"; echo "$input" > "$repo/$input" ;;
        *) mkdir -p "$repo/$input"; echo "$input" > "$repo/$input/file" ;;
    esac
done < <("$repo_root/scripts/stage-ipad-app.sh" --print-inputs)
echo docs > "$repo/docs/README"
git -C "$repo" init -q
git -C "$repo" add -A
git -C "$repo" -c user.name=check -c user.email=check@invalid commit -q -m first

cat > "$t/build" <<'B'
#!/bin/bash
n=$(( $(cat "$COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$COUNT"
sleep "${FAKE_BUILD_SLEEP:-0}"
mkdir -p "$2/AppShare.app"; echo "build $n $(cat "$1/VERSION")" > "$2/AppShare.app/AppShare"
printf '%s\n' "$3" > "$2/AppShare.app/build"
cat "$1/VERSION" > "$2/AppShare.app/version"
B
cat > "$t/verify" <<'V'
#!/bin/bash
[ "$1" = verify ] && [ -f "$2" ] || exit 1
build="$(/usr/bin/unzip -p "$2" Payload/AppShare.app/build)"
version="$(/usr/bin/unzip -p "$2" Payload/AppShare.app/version)"
printf '{"bundleId":"dev.appshare.ipad","version":"%s","build":"%s","sha256":"x","shareExtension":false}\n' "$version" "$build"
V
# APPSHARE_STAGE_PS: <pid>. alive.<pid> holds a token to report (exit 0, found). pause_at.<pid>
# holds a call number: that call announces reached.<pid> and waits for go.<pid>. fail.<pid> holds
# an exit status for an observer failure, with its message in failmsg.<pid>. Otherwise the pid is
# reported absent (exit 1, nothing).
cat > "$t/observer" <<'O'
#!/bin/bash
pid="$1"
state="${FAKE_PS_STATE:?}"
n=$(cat "$state/calls.$pid" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$state/calls.$pid"
if [ -f "$state/pause_at.$pid" ] && [ "$n" = "$(cat "$state/pause_at.$pid")" ]; then
    : > "$state/reached.$pid"
    i=0
    while [ ! -f "$state/go.$pid" ] && [ "$i" -lt 400 ]; do sleep 0.05; i=$((i + 1)); done
fi
if [ -f "$state/fail.$pid" ]; then
    [ -f "$state/failmsg.$pid" ] && cat "$state/failmsg.$pid"
    exit "$(cat "$state/fail.$pid")"
fi
if [ -f "$state/alive.$pid" ]; then cat "$state/alive.$pid"; exit 0; fi
exit 1
O
chmod +x "$t/build" "$t/verify" "$t/observer"

export COUNT="$t/count" APPSHARE_STAGE_BUILD="$t/build" APPSHARE_STAGE_VERIFY="$t/verify" \
       APPSHARE_STAGE_TOOLCHAIN="Xcode check" APPSHARE_STAGE_GO="go check" \
       APPSHARE_STAGE_PS="$t/observer" FAKE_PS_STATE="$t/ps" APPSHARE_BUILD_STATE_DIR="$t/build-state"
unset APPSHARE_BUILD_NUMBER
reset_ps() { rm -rf "$t/ps"; mkdir -p "$t/ps"; }
runs() { cat "$COUNT" 2>/dev/null || echo 0; }
stage() { "$repo/scripts/stage-ipad-app.sh" --out "$1" 2>"$2"; }
stage_taking() { "$repo/scripts/stage-ipad-app.sh" --out "$1" --take-lock 2>"$2"; }
logged() { grep -q -- "$1" "$2"; }
stored() { [ -f "$1/AppShare.ipa" ] && [ -f "$1/AppShare.ipa.stamp" ]; }
# The stable lock is still there, with the v2 format, and nothing held in it.
released() {
    [ -d "$1/.stage.lock" ] && [ -f "$1/.stage.lock/format" ] && \
        [ ! -e "$1/.stage.lock/owner" ] && [ ! -e "$1/.stage.lock/takeover" ] && [ ! -e "$1/.stage.lock/pid" ]
}
held_by() { [ -f "$1/.stage.lock/owner" ] && [ "$(sed -n 's/^pid=//p' "$1/.stage.lock/owner")" = "$2" ]; }
v2_lock() { mkdir -p "$1/.stage.lock"; printf 'appshare-stage-lock 2\n' > "$1/.stage.lock/format"; }
owner_record() {   # FILE PID TOKEN
    printf 'format=2\npid=%s\ntoken=%s\nnonce=fixture\nhost=fixture\nsince=2000-01-01T00:00:00Z\n' "$2" "$3" > "$1"
}
dead_pid() { local p=999999; while kill -0 "$p" 2>/dev/null; do p=$((p + 1)); done; printf '%s\n' "$p"; }
run_limited() {   # SECONDS COMMAND...: stop it after SECONDS; 124 when it had to
    local secs="$1" i=0 pid; shift
    "$@" & pid=$!
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt $((secs * 10)) ]; do sleep 0.1; i=$((i + 1)); done
    if kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        return 124
    fi
    wait "$pid"
}
wait_for() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; [ -e "$1" ]; }
wait_log() { local i=0; while ! grep -q -- "$1" "$2" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; grep -q -- "$1" "$2"; }
wait_gone() { local i=0; while [ -e "$1" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; [ ! -e "$1" ]; }
sha() { shasum -a 256 < "$1" | awk '{print $1}'; }

# A v2 lock with no owner is free: no grace period, no initializer to wait for.
reset_ps
store="$t/ownerless"; log="$t/ownerless.log"
v2_lock "$store"
before="$(runs)"
check "an ownerless v2 lock is taken at once" stage "$store" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  and the stable lock stays, released" released "$store"
check "  with the IPA and stamp" stored "$store"

# A provably dead owner is taken over, and only its own record is replaced.
reset_ps
store="$t/dead"; log="$t/dead.log"
pid="$(dead_pid)"; v2_lock "$store"; owner_record "$store/.stage.lock/owner" "$pid" "old"
before="$(runs)"
check "a dead owner's lock is taken over" stage "$store" "$log"
check "  and said so" logged "taking over the lock of exited process $pid" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  releasing the owner record" released "$store"

# The lock is held for the whole run, not just around the acquisition.
reset_ps
store="$t/held"; log="$t/held.log"
FAKE_BUILD_SLEEP=1 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" & holder=$!
pids+=("$holder")
check "the lock is held while the build runs" wait_for "$store/.stage.lock/owner"
check "  by the stager" held_by "$store" "$holder"
wait "$holder"
check "  and released after it" released "$store"

# An unknown owner (a garbage pid) is kept, never killed.
reset_ps
store="$t/garbage"; log="$t/garbage.log"
v2_lock "$store"; owner_record "$store/.stage.lock/owner" "not-a-pid" "?"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "an unknown owner keeps the lock" same "$status" 124
check "  nothing was built" same "$(runs)" "$before"

# EPERM: pid 1 belongs to root. kill -0 may only probe it; the empty observer must not make it dead.
if [ "$(id -u)" != 0 ]; then
    reset_ps
    store="$t/eperm"; log="$t/eperm.log"
    v2_lock "$store"; owner_record "$store/.stage.lock/owner" 1 "launchd"
    kept="$(sha "$store/.stage.lock/owner")"; before="$(runs)"
    "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" & waiter=$!
    pids+=("$waiter")
    check "a permission-denied owner is kept, even with an empty observer" wait_log "waiting for another stage run" "$log"
    check "  the lock is still there" same "$(sha "$store/.stage.lock/owner")" "$kept"
    check "  nothing was built" same "$(runs)" "$before"
    check "  and it is still waiting" kill -0 "$waiter"
    kill -TERM "$waiter" 2>/dev/null || true
    wait "$waiter" 2>/dev/null || true
fi

# An unreadable owner is unknown, never dead.
if [ "$(id -u)" != 0 ]; then
    reset_ps
    store="$t/unreadable"; log="$t/unreadable.log"
    v2_lock "$store"; owner_record "$store/.stage.lock/owner" "$(dead_pid)" "old"; chmod 000 "$store/.stage.lock/owner"
    before="$(runs)"; status=0
    run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
    check "an unreadable owner keeps the lock" same "$status" 124
    check "  nothing was built" same "$(runs)" "$before"
    chmod 600 "$store/.stage.lock/owner"
fi

# An observer that fails, or reports nothing successfully, is not evidence of death.
for mode in fail empty; do
    reset_ps
    store="$t/observer-$mode"; log="$t/observer-$mode.log"
    pid="$(dead_pid)"; v2_lock "$store"; owner_record "$store/.stage.lock/owner" "$pid" "old"
    if [ "$mode" = fail ]; then
        echo 2 > "$t/ps/fail.$pid"; echo "observer broke" > "$t/ps/failmsg.$pid"
    else
        echo 0 > "$t/ps/fail.$pid"
    fi
    before="$(runs)"; status=0
    run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
    check "an observer that $mode keeps the lock" same "$status" 124
    check "  nothing was built" same "$(runs)" "$before"
    check "  and the owner is untouched" [ -f "$store/.stage.lock/owner" ]
done

# A pid reused while the takeover is being re-checked is not stolen.
reset_ps
store="$t/reuse"; log="$t/reuse.log"
pid="$(dead_pid)"; v2_lock "$store"; owner_record "$store/.stage.lock/owner" "$pid" "old-token"
echo 2 > "$t/ps/pause_at.$pid"
before="$(runs)"
"$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" & reclaimer=$!
pids+=("$reclaimer")
check "a pid reused during the takeover is seen" wait_for "$t/ps/reached.$pid"
kept="$(sha "$store/.stage.lock/owner")"
echo "new-token" > "$t/ps/alive.$pid"
: > "$t/ps/go.$pid"
check "  so the owner record is not stolen" wait_log "waiting for another stage run" "$log"
check "  with its identity unchanged" same "$(sha "$store/.stage.lock/owner")" "$kept"
check "  the claim removed" wait_gone "$store/.stage.lock/takeover"
check "  without building" same "$(runs)" "$before"
kill -TERM "$reclaimer" 2>/dev/null || true
wait "$reclaimer" 2>/dev/null || true
check "  and the lock survives it" [ -f "$store/.stage.lock/owner" ]

# Two stagers take one dead lock over exactly once: one builds, the other then skips.
reset_ps
store="$t/contended"; log1="$t/contended.1.log"; log2="$t/contended.2.log"
pid="$(dead_pid)"; v2_lock "$store"; owner_record "$store/.stage.lock/owner" "$pid" "old"
before="$(runs)"
FAKE_BUILD_SLEEP=1 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log1" & first=$!
FAKE_BUILD_SLEEP=1 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log2" & second=$!
pids+=("$first" "$second")
rc1=0; rc2=0; wait "$first" || rc1=$?; wait "$second" || rc2=$?
check "two stagers take a dead lock over exactly once" same "$(runs)" "$((before + 1))"
check "  both runs succeed" same "$rc1,$rc2" "0,0"
check "  and the lock is released" released "$store"
check "  with the IPA and stamp" stored "$store"
check "  and no lock nested in the lock" [ ! -e "$store/.stage.lock/.stage.lock" ]
check "  nor in the store" same "$(find "$store" -name .stage.lock | wc -l | tr -d ' ')" 1

# The lock path replaced during a takeover (a canonical-path contender): the re-check sees the
# new identity, leaves it, and never nests one lock in the other or reports a false success.
reset_ps
store="$t/canonical"; log="$t/canonical.log"
pid="$(dead_pid)"; v2_lock "$store"; owner_record "$store/.stage.lock/owner" "$pid" "old-token"
echo 2 > "$t/ps/pause_at.$pid"
before="$(runs)"
"$repo/scripts/stage-ipad-app.sh" --out "$store/." 2>"$log" & reclaimer=$!
pids+=("$reclaimer")
check "a lock path replaced during the takeover is seen" wait_for "$t/ps/reached.$pid"
mv "$store/.stage.lock" "$t/replaced.lock"
mkdir "$store/.stage.lock"
printf 'appshare-stage-lock 2\n' > "$store/.stage.lock/format"
owner_record "$store/.stage.lock/owner" "$$" "replacement"
: > "$t/ps/go.$pid"
check "  the takeover gives up on the old owner" wait_log "waiting for another stage run (pid $pid)" "$log"
sleep 1
check "  the replacement keeps its owner" held_by "$store" "$$"
check "  no lock is nested in the replacement" [ ! -e "$store/.stage.lock/.stage.lock" ]
check "  nor in the replaced one" [ ! -e "$t/replaced.lock/.stage.lock" ]
check "  the replacement is still the only lock" same "$(find "$store" -name .stage.lock | wc -l | tr -d ' ')" 1
check "  without building" same "$(runs)" "$before"
check "  and without storing an IPA" [ ! -e "$store/AppShare.ipa" ]
kill -TERM "$reclaimer" 2>/dev/null || true
wait "$reclaimer" 2>/dev/null || true
check "  and the replacement survives it" held_by "$store" "$$"

# Legacy (pre-v2) markers are never guessed dead, whatever their age.
for kind in pid empty-pid; do
    reset_ps
    store="$t/legacy-$kind"; log="$t/legacy-$kind.log"
    mkdir -p "$store/.stage.lock"; touch -t 200001010000 "$store/.stage.lock"
    if [ "$kind" = pid ]; then echo "$(dead_pid)" > "$store/.stage.lock/pid"; else : > "$store/.stage.lock/pid"; fi
    kept="$(cat "$store/.stage.lock/pid" | shasum -a 256)"
    before="$(runs)"; status=0
    run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
    check "a legacy $kind lock is never guessed dead, even when old" same "$status" 124
    check "  the marker is untouched" same "$(cat "$store/.stage.lock/pid" | shasum -a 256)" "$kept"
    check "  no v2 format is written" [ ! -e "$store/.stage.lock/format" ]
    check "  nothing was built" same "$(runs)" "$before"
    if [ "$kind" = empty-pid ]; then
        status=0
        run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" --take-lock 2>"$log" || status=$?
        check "  --take-lock refuses an ownerless legacy marker too" same "$status" 124
        check "  leaving the marker" same "$(cat "$store/.stage.lock/pid" | shasum -a 256)" "$kept"
    fi
done

# --take-lock transitions a legacy marker only when its owner is provably gone.
reset_ps
store="$t/legacy-dead"; log="$t/legacy-dead.log"
mkdir -p "$store/.stage.lock"; pid="$(dead_pid)"; echo "$pid" > "$store/.stage.lock/pid"
before="$(runs)"
check "--take-lock transitions a legacy lock with a dead owner" stage_taking "$store" "$log"
check "  and said so" logged "taking over the legacy stage lock of exited process $pid" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  removing the legacy pid" [ ! -e "$store/.stage.lock/pid" ]
check "  and releasing the v2 lock" released "$store"

reset_ps
store="$t/legacy-live"; log="$t/legacy-live.log"
mkdir -p "$store/.stage.lock"; echo "$$" > "$store/.stage.lock/pid"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" --take-lock 2>"$log" || status=$?
check "--take-lock keeps a legacy lock with a live owner" same "$status" 124
check "  the pid is untouched" same "$(cat "$store/.stage.lock/pid")" "$$"
check "  nothing was built" same "$(runs)" "$before"
# The old stager's own release: its pid file goes, then its now-empty directory.
rm -f "$store/.stage.lock/pid"; rmdir "$store/.stage.lock"
check "once the old stager releases, the v2 stager runs" stage "$store" "$log"
check "  building once" same "$(runs)" "$((before + 1))"

# Mixed stagers: a v2 directory that still carries a legacy pid is conservative while the pid may
# be alive; --take-lock removes it only when it is provably gone.
reset_ps
store="$t/mixed"; log="$t/mixed.log"
v2_lock "$store"; owner_record "$store/.stage.lock/owner" "$(dead_pid)" "old"; echo "$(dead_pid)" > "$store/.stage.lock/pid"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "a mixed marker is kept" same "$status" 124
check "  nothing was built" same "$(runs)" "$before"
status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" --take-lock 2>"$log" || status=$?
check "  and --take-lock does not remove it beside a v2 owner" same "$status" 124
check "  the v2 owner is untouched" [ -f "$store/.stage.lock/owner" ]

reset_ps
store="$t/mixed-dead"; log="$t/mixed-dead.log"
v2_lock "$store"; echo "$(dead_pid)" > "$store/.stage.lock/pid"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "a legacy pid in a v2 directory is kept without --take-lock" same "$status" 124
check "  nothing was built" same "$(runs)" "$before"
check "--take-lock transitions the dead legacy pid" stage_taking "$store" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  removing the pid" [ ! -e "$store/.stage.lock/pid" ]
check "  and releasing the v2 lock" released "$store"

# An uninitialized lock directory could be a paused initializer: no age makes it dead.
reset_ps
store="$t/uninitialized"; log="$t/uninitialized.log"
mkdir -p "$store/.stage.lock"; touch -t 200001010000 "$store/.stage.lock"
before="$(runs)"
for flag in "" "--take-lock"; do
    status=0
    run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" $flag 2>"$log" || status=$?
    check "an uninitialized lock directory is kept${flag:+ with --take-lock}" same "$status" 124
    check "  no format is written" [ ! -e "$store/.stage.lock/format" ]
    check "  nothing was built" same "$(runs)" "$before"
done

# A takeover claim left by a crashed reclaimer: kept while it may be alive, removed explicitly
# only when its owner is provably gone.
reset_ps
store="$t/claim-dead"; log="$t/claim-dead.log"
v2_lock "$store"
printf 'format=2\npid=%s\ntoken=old\nnonce=crashed\nhost=fixture\nsince=x\n' "$(dead_pid)" > "$store/.stage.lock/takeover"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "a stalled takeover claim is kept" same "$status" 124
check "  nothing was built" same "$(runs)" "$before"
check "--take-lock removes a takeover claim with a dead owner" stage_taking "$store" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  and releasing the lock" released "$store"

reset_ps
store="$t/claim-live"; log="$t/claim-live.log"
v2_lock "$store"
printf 'format=2\npid=%s\ntoken=live\nnonce=live\nhost=fixture\nsince=x\n' "$$" > "$store/.stage.lock/takeover"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" --take-lock 2>"$log" || status=$?
check "--take-lock keeps a takeover claim with a live owner" same "$status" 124
check "  the claim is untouched" [ -f "$store/.stage.lock/takeover" ]
check "  nothing was built" same "$(runs)" "$before"

# A run that cannot acquire or observe keeps the live lock and the stored IPA and stamp.
reset_ps
store="$t/preserve"; log="$t/preserve.log"
check "a first run stores the IPA" stage "$store" "$log"
ipa_before="$(sha "$store/AppShare.ipa")"; stamp_before="$(sha "$store/AppShare.ipa.stamp")"
owner_record "$store/.stage.lock/owner" "$$" "live"
owner_before="$(sha "$store/.stage.lock/owner")"
status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "a live lock stops the run" same "$status" 124
check "  keeping the owner" same "$(sha "$store/.stage.lock/owner")" "$owner_before"
check "  and the stored IPA" same "$(sha "$store/AppShare.ipa")" "$ipa_before"
check "  and the stored stamp" same "$(sha "$store/AppShare.ipa.stamp")" "$stamp_before"
rm -f "$store/.stage.lock/owner"

echo "ipad-stage-lock: $((checks - failures)) of $checks checks passed"
[ "$failures" = 0 ]
