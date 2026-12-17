#!/bin/bash
# The lock in scripts/stage-ipad-app.sh, in a throwaway git repository and temporary --out folders
# with fake build, verifier, toolchain and process observer hooks (APPSHARE_STAGE_PS): never
# xcodebuild, never the real ios-developer folder or its lock. An unreadable owner, or one that
# cannot be told from a live process, keeps the lock; a stale lock is taken over exactly once,
# even by two reclaimers at once; a reused pid is never stolen from; an ownerless lock is taken
# over only when old, and a dead owner's is taken over.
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
trap 'rm -rf "$t"' EXIT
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
# APPSHARE_STAGE_PS: <pid>. A token means the pid is taken as alive. reuse.<pid> makes the pid dead
# until $FAKE_PS_STATE/go exists, announcing its first look as reached.<pid>; barrier.<pid> holds
# every observer call until two of them are waiting, so two stagers reclaim at the same moment.
cat > "$t/observer" <<'O'
#!/bin/bash
pid="$1"
state="${FAKE_PS_STATE:?}"
if [ -f "$state/reuse.$pid" ]; then
    if [ -f "$state/go" ]; then echo "reused at $pid"; exit 0; fi
    : > "$state/reached.$pid"
    for _ in $(seq 1 200); do [ -f "$state/go" ] && break; sleep 0.05; done
    exit 0
fi
if [ -f "$state/barrier.$pid" ]; then
    : > "$state/waiter.$pid.$$"
    for _ in $(seq 1 200); do
        [ "$(find "$state" -name "waiter.$pid.*" | wc -l | tr -d ' ')" -ge 2 ] && break
        sleep 0.05
    done
fi
[ -f "$state/alive.$pid" ] && echo "alive at $pid"
exit 0
O
chmod +x "$t/build" "$t/verify" "$t/observer"

export COUNT="$t/count" APPSHARE_STAGE_BUILD="$t/build" APPSHARE_STAGE_VERIFY="$t/verify" \
       APPSHARE_STAGE_TOOLCHAIN="Xcode check" APPSHARE_STAGE_GO="go check" \
       APPSHARE_STAGE_PS="$t/observer" FAKE_PS_STATE="$t/ps" APPSHARE_BUILD_STATE_DIR="$t/build-state"
unset APPSHARE_BUILD_NUMBER
reset_ps() { rm -rf "$t/ps"; mkdir -p "$t/ps"; }
runs() { cat "$COUNT" 2>/dev/null || echo 0; }
stage() { "$repo/scripts/stage-ipad-app.sh" --out "$1" 2>"$2"; }
locked() { [ -d "$1/.stage.lock" ]; }
stored() { [ -f "$1/AppShare.ipa" ] && [ -f "$1/AppShare.ipa.stamp" ]; }
logged() { grep -q -- "$1" "$2"; }
dead_pid() {   # a pid no process has
    local p=999999
    while kill -0 "$p" 2>/dev/null; do p=$((p + 1)); done
    printf '%s\n' "$p"
}
# run_limited SECONDS COMMAND...: stops COMMAND after SECONDS; 124 when it had to.
run_limited() {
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
wait_for_lock_owner() {   # DIR PID: until DIR/.stage.lock exists again with that pid
    local i=0
    while [ "$(cat "$1/.stage.lock/pid" 2>/dev/null)" != "$2" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ "$(cat "$1/.stage.lock/pid" 2>/dev/null)" = "$2" ]
}

reset_ps
if [ "$(id -u)" != 0 ]; then   # as root, chmod 000 is still readable
    store="$t/unreadable"; log="$t/unreadable.log"
    mkdir -p "$store/.stage.lock"; echo 999999 > "$store/.stage.lock/pid"; chmod 000 "$store/.stage.lock/pid"
    before="$(runs)"; status=0
    run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
    check "an unreadable owner keeps the lock" same "$status" 124
    check "  the lock is still there" locked "$store"
    check "  nothing was built" same "$(runs)" "$before"
    check "  and it says it waits" logged "waiting for another stage run" "$log"
    chmod 600 "$store/.stage.lock/pid"
    check "  with the pid file untouched" same "$(cat "$store/.stage.lock/pid")" 999999
fi

reset_ps
store="$t/unsignalable"; log="$t/unsignalable.log"
pid="$(dead_pid)"; mkdir -p "$store/.stage.lock"; echo "$pid" > "$store/.stage.lock/pid"; : > "$t/ps/alive.$pid"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "an owner that cannot be signalled keeps the lock" same "$status" 124
check "  the lock is still there" locked "$store"
check "  nothing was built" same "$(runs)" "$before"
check "  and it waits for that pid" logged "waiting for another stage run (pid $pid)" "$log"

reset_ps
store="$t/garbage"; log="$t/garbage.log"
mkdir -p "$store/.stage.lock"; echo "not-a-pid" > "$store/.stage.lock/pid"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "an unknown owner keeps the lock" same "$status" 124
check "  the lock is still there" locked "$store"
check "  nothing was built" same "$(runs)" "$before"

reset_ps
store="$t/fresh"; log="$t/fresh.log"
mkdir -p "$store/.stage.lock"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "a fresh ownerless lock is left alone" same "$status" 124
check "  the lock is still there" locked "$store"
check "  nothing was built" same "$(runs)" "$before"
check "  and it says it waits" logged "waiting for another stage run" "$log"

reset_ps
store="$t/ownerless"; log="$t/ownerless.log"
mkdir -p "$store/.stage.lock"; touch -t 200001010000 "$store/.stage.lock"
before="$(runs)"
check "an old ownerless lock is taken over" stage "$store" "$log"
check "  and said so" logged "taking over a lock left without an owner" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  releasing the lock" [ ! -e "$store/.stage.lock" ]
check "  and storing the IPA and stamp" stored "$store"

reset_ps
store="$t/empty"; log="$t/empty.log"
mkdir -p "$store/.stage.lock"; : > "$store/.stage.lock/pid"; touch -t 200001010000 "$store/.stage.lock"
before="$(runs)"
check "an old empty pid file is taken over" stage "$store" "$log"
check "  and said so" logged "taking over a lock left without an owner" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  releasing the lock" [ ! -e "$store/.stage.lock" ]

reset_ps
store="$t/dead"; log="$t/dead.log"
pid="$(dead_pid)"; mkdir -p "$store/.stage.lock"; echo "$pid" > "$store/.stage.lock/pid"
before="$(runs)"
check "a dead owner's lock is taken over" stage "$store" "$log"
check "  and said so" logged "taking over the lock of exited process $pid" "$log"
check "  building once" same "$(runs)" "$((before + 1))"
check "  releasing the lock" [ ! -e "$store/.stage.lock" ]
check "  and storing the IPA and stamp" stored "$store"

reset_ps
store="$t/live"; log="$t/live.log"
mkdir -p "$store/.stage.lock"; echo "$$" > "$store/.stage.lock/pid"
before="$(runs)"; status=0
run_limited 2 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" || status=$?
check "a live (reused) pid keeps the lock" same "$status" 124
check "  the lock is still there" locked "$store"
check "  nothing was built" same "$(runs)" "$before"
check "  and it waits for that pid" logged "waiting for another stage run (pid $$)" "$log"

reset_ps
store="$t/reuse"; log="$t/reuse.log"
pid="$(dead_pid)"; mkdir -p "$store/.stage.lock"; echo "$pid" > "$store/.stage.lock/pid"; : > "$t/ps/reuse.$pid"
before="$(runs)"
"$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log" & reclaimer=$!
check "a pid reused during the takeover is seen" wait_for "$t/ps/reached.$pid"
: > "$t/ps/go"
check "  so the lock is put back" wait_for_lock_owner "$store" "$pid"
check "  with its pid" same "$(cat "$store/.stage.lock/pid")" "$pid"
check "  and the reclaimer waits" wait_log "waiting for another stage run" "$log"
check "  without building" same "$(runs)" "$before"
kill -TERM "$reclaimer" 2>/dev/null || true
wait "$reclaimer" 2>/dev/null || true
check "  and the lock survives it" locked "$store"

reset_ps
store="$t/contended"; log1="$t/contended.1.log"; log2="$t/contended.2.log"
pid="$(dead_pid)"; mkdir -p "$store/.stage.lock"; echo "$pid" > "$store/.stage.lock/pid"; : > "$t/ps/barrier.$pid"
before="$(runs)"
FAKE_BUILD_SLEEP=1 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log1" & first=$!
FAKE_BUILD_SLEEP=1 "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log2" & second=$!
rc1=0; rc2=0; wait "$first" || rc1=$?; wait "$second" || rc2=$?
check "two reclaimers take a stale lock over exactly once" same "$(runs)" "$((before + 1))"
check "  both runs succeed" same "$rc1,$rc2" "0,0"
check "  and the lock is released" [ ! -e "$store/.stage.lock" ]
check "  with the IPA and stamp stored" stored "$store"

echo "ipad-stage-lock: $((checks - failures)) of $checks checks passed"
[ "$failures" = 0 ]
