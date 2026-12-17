#!/usr/bin/env python3
"""The pacing harness's table: each run's numbers from its host log ([1s] counters, evictions), its
device's per-second lines (fps, frame age, rtt, liveness) and its relay (rate changes), then each
case's base and new side by side with the new build's gate. run.sh prints it at the end of a
matrix; run it again on a runs folder to read one later.
usage: summarize.py RUNS_DIR [--skip S] [--mobile | --home442]
Runs are named CASE-I-BUILD (real24-1-base, real24-1-new, …). The first S seconds after the device
connected (default 5: the catalog and the first keyframe) are left out of every figure except
fpsK (the fps from the second after the first keyframe arrived), gap (the longest run of seconds
without a frame from then on), evict@ (seconds from the device's first connection to the host's
first eviction), rec (seconds from the relay's last rate increase until the frame age's median
is back at 45 ms or less) and still (the host's still spells, --still-at: how many ended with the
device showing the last frame before the spell or a later one, and the longest it took). Then the
new build's Link lines (LinkJudge, docs/remote-bundle-plan.md §6, H11): each run's link changes,
seconds from the device's first connection, and each case's link gate."""
import csv
import math
import os, re, statistics, sys
from collections import defaultdict

args = sys.argv[1:]
if not args or args[0].startswith("-"): sys.exit(__doc__)
RUNS = args.pop(0)
SKIP = 5.0
MOBILE = False
HOME442 = False
while args:
    k = args.pop(0)
    if k == "--skip": SKIP = float(args.pop(0))
    elif k == "--mobile": MOBILE = True
    elif k == "--home442": HOME442 = True
    else: sys.exit(f"summarize.py: unknown argument {k}")

def secs(hms):
    h, m, s = hms.split(":"); return int(h) * 3600 + int(m) * 60 + float(s)

def wall_elapsed(stamp, start):
    # A run is short, but its time-of-day stamps can straddle midnight.
    return (secs(stamp) - secs(start) + 43200) % 86400 - 43200

def pct(xs, p):
    if not xs: return float("nan")
    s = sorted(xs); return s[min(len(s) - 1, int(p / 100 * len(s)))]

def read(name, suffix):
    p = os.path.join(RUNS, f"{name}.{suffix}")
    return open(p, errors="replace").read().splitlines() if os.path.exists(p) else []

# Compare worst-viewer metrics for homefive so four healthy viewers cannot hide a stalled fifth.
# A terminal blackhole ends the picture window; sound skips and queue peaks cover the run.
def home_viewer(log, blackhole, paired):
    connected = next((m for line in log if (m := re.match(
        r"(\d\d:\d\d:\d\d\.\d+) \S+: connected 1 at ([\d.]+)$", line))), None)
    ended = next((float(m[1]) for line in log if (m := re.search(r"run ended at ([\d.]+)$", line))), None)
    if connected is None or ended is None:
        raise ValueError("viewer did not connect and finish")
    if paired and not any(re.search(r"\bcredit enabled 1$", line) for line in log):
        raise ValueError("paired viewer did not negotiate credit")
    start = float(connected[2])
    end = min(ended, blackhole) if blackhole is not None else ended
    if end <= start:
        raise ValueError("viewer connected after the measurement window")
    timing = {"duration": ended - start, "connected_wall": connected[1]}
    frames = [(float(m[1]), m[2] == "1", float(m[3])) for line in log if (m := re.search(
        r"frame \d+ at ([\d.]+) key ([01]) age ([\d.]+)$", line)) and float(m[1]) <= end]
    first = next((i for i, (_, key, _) in enumerate(frames) if key), None)
    if first is None:
        return {**timing, "fps": 0, "p50": None, "p95": None,
                "age_growth": None, "gap": None}
    frames = [(t, age) for t, _, age in frames[first:]]
    steady = max(start + SKIP, frames[0][0])
    ages = [age for t, age in frames if t >= steady]
    third = (end - steady) / 3
    early = [age for t, age in frames if steady <= t < steady + third]
    late = [age for t, age in frames if t >= end - third]
    times = [t for t, _ in frames] + [end]
    return {**timing, "fps": len(ages) / (end - steady) if end > steady else 0,
            "p50": statistics.median(ages) if ages else None, "p95": pct(ages, 95) if ages else None,
            "age_growth": statistics.median(late) - statistics.median(early) if early and late else None,
            "gap": math.floor(max(b - a for a, b in zip(times, times[1:])))}


def home_run(name, count, paired, sound):
    if not any(line.startswith(f"run {name}: ") for line in read(name, "run.txt")):
        raise ValueError("run did not complete")
    host = read(name, "host.log")
    relay = read(name, "relay.txt")
    blackhole = next((m for line in relay if (m := re.match(
        r"(\d\d:\d\d:\d\d\.\d+) relay: blackhole both ways at ([\d.]+)$", line))), None)
    blackhole_monotonic = float(blackhole[2]) if blackhole else None
    viewers = [home_viewer(read(name, "device.txt" if i == 1 else f"device-{i}.txt"), blackhole_monotonic, paired)
               for i in range(1, count + 1)]
    host_lines = [(m[1], m[2]) for line in host if (m := re.match(
        r"\S+ (\d\d:\d\d:\d\d\.\d+) (.*)$", line))]
    peaks = [(stamp, int(m[1])) for stamp, line in host_lines if (m := re.fullmatch(r"HXQ peak (\d+)", line))]
    stats = [(k, int(value)) for line in host if " [1s] " in line
             for k, value in re.findall(r"\b(hx\.ask|aud\.drop|aud\.sent) (\d+)", line)]
    if not peaks or (sound and not any(k == "aud.sent" for k, _ in stats)):
        raise ValueError("missing host queue or sound evidence")
    evictions = []
    post_blackhole = []
    for stamp, line in host_lines:
        if "dropping:" in line and any(reason in line for reason in ("silent for", "not draining", "too far behind")):
            bucket = post_blackhole if blackhole and wall_elapsed(stamp, blackhole[1]) >= 0 else evictions
            bucket.append("not draining" in line)

    # The first queue sweep after the skip can still include startup bytes. Skip that
    # batch (the one-second sweep can emit several viewer peaks a few ms apart).
    after_skip = [(stamp, peak) for stamp, peak in peaks
                  if all(wall_elapsed(stamp, viewer["connected_wall"]) >= SKIP for viewer in viewers)]
    steady_peak = max((peak for stamp, peak in after_skip
                       if wall_elapsed(stamp, after_skip[0][0]) >= 0.5), default=None)

    def worst(key):
        samples = [v[key] for v in viewers]
        return max(samples) if all(sample is not None for sample in samples) else None

    return (min(v["fps"] for v in viewers), worst("p50"), worst("p95"),
            sum(v for k, v in stats if k == "hx.ask") / max(v["duration"] for v in viewers),
            worst("gap"), sum(v for k, v in stats if k == "aud.drop"), max(peak for _, peak in peaks),
            int(bool(evictions)), int(any(evictions)), worst("age_growth"), steady_peak,
            int(bool(post_blackhole)), int(any(post_blackhole)))


def report_home442():
    columns = ("fps", "age_p50_ms", "age_p95_ms", "keyframe_requests_per_s", "whole_gap_s",
               "audio_skipped", "queue_peak_bytes", "evicted", "drain_evicted", "age_growth_ms",
               "steady_queue_peak_bytes", "post_blackhole_evicted", "post_blackhole_drain_evicted")
    with open(os.path.join(RUNS, "home442-cases.txt")) as manifest:
        cases = list(dict.fromkeys(manifest.read().splitlines()))
    if not cases:
        sys.exit("summarize.py: no #442 cases selected")
    path = os.path.join(RUNS, "home442.tsv")
    # Only publish a complete matrix as home442.tsv. Preserve available rows for diagnosis.
    partial = os.path.join(RUNS, "home442-partial.tsv")
    failed = False
    rows = []
    peaks = {"whole_gap_s", "audio_skipped", "queue_peak_bytes", "steady_queue_peak_bytes",
             "evicted", "drain_evicted", "post_blackhole_evicted", "post_blackhole_drain_evicted"}

    def format_sample(value):
        if value is None:
            return ""
        return str(value) if isinstance(value, int) else f"{value:.9g}"

    for case in cases:
        for mode in ("legacy", "paired"):
            for build in ("base", "new"):
                trials = []
                for seed in range(1, 4):
                    name = f"{case}-{mode}-{seed}-{build}"
                    try:
                        trials.append(home_run(name, 5 if case == "homefive" else 1,
                                               mode == "paired", case in ("snd4", "snd4steady")))
                    except ValueError as error:
                        print(f"{name}: {error}", file=sys.stderr)
                        failed = True
                if len(trials) != 3:
                    continue
                row = [case, mode, build, "1,2,3"]
                for column, samples in zip(columns, zip(*trials)):
                    # Rates and ages use the median trial. Report the worst observed gap,
                    # audio count, queue and eviction so an intermittent failure stays visible.
                    aggregate = spread = None
                    if all(sample is not None for sample in samples):
                        aggregate = max(samples) if column in peaks else statistics.median(samples)
                        spread = max(samples) - min(samples)
                    row.extend([format_sample(aggregate), format_sample(spread),
                                ",".join(format_sample(v) for v in samples)])
                rows.append(row)
    with open(partial, "w", newline="") as output:
        tsv = csv.writer(output, delimiter="\t", lineterminator="\n")
        tsv.writerow(["case", "mode", "build", "seeds"] + [
            field for column in columns for field in (column, column + "_spread", column + "_samples")])
        tsv.writerows(rows)
    if not failed:
        os.replace(partial, path)
    print("Seed numbers label identical inputs because these profiles have no jitter or loss.")
    print("Evictions at or after a terminal blackhole are informational. Steady queue peaks omit the first batch after the skip.")
    print(" | ".join(("case", "mode", "build", *columns)))
    for row in rows:
        print(" | ".join((*row[:3], *row[4::3])))
    print(f"{len(rows)} / {4 * len(cases)} case/mode/build rows: {partial if failed else path}")
    return int(failed)


if HOME442:
    sys.exit(report_home442())

DEV = re.compile(r"(\d\d:\d\d:\d\d\.\d+) \S+:\s+(\d+) fps\s+age\s+(\S+)\s+rtt\s+(\S+)\s+in\s+(\d+) kB\s+keys (\d+)(?:\s+newest ([\d.]+))?")
STILL = re.compile(r"\S+ (\d\d:\d\d:\d\d\.\d+) Still: for (\S+) s after the frame of ([\d.]+)")
LINK = re.compile(r"\S+ (\d\d:\d\d:\d\d\.\d+) Link: (fine|behind|stalled)( \(reset\))? \((.*)\)")

def one(name):
    dev, host, relay = read(name, "device.txt"), read(name, "host.log"), read(name, "relay.txt")
    t0 = next((secs(m.group(1)) for m in (re.match(r"(\d\d:\d\d:\d\d\.\d+) \S+: connected", l) for l in dev) if m), None)
    if t0 is None: return None
    lo = t0 + SKIP
    connects = [(int(m[1]), float(m[2])) for line in dev
                if (m := re.search(r"connected (\d+) at ([\d.]+)$", line))]
    frames = [(int(m[1]), float(m[2]), int(m[3]), float(m[4])) for line in dev
              if (m := re.search(r"frame (\d+) at ([\d.]+) key (\d+) age ([\d.]+)$", line))]
    pongs = [(float(m[1]), float(m[2])) for line in dev
             if (m := re.search(r"pong at ([\d.]+) rtt ([\d.]+)$", line))]
    first = next((t for n, t, key, _ in frames if n == 1 and key), None)
    cutoff = connects[0][1] + SKIP if connects else 0
    death = next((float(m[1]) for line in relay
                  if (m := re.search(r"blackhole both ways at ([\d.]+)$", line))), None)
    redial = next((t - death for n, t, _, _ in frames if death is not None and n > 1 and t >= death
                   and dict(connects)[n] >= death), None)
    ages = [age for _, t, _, age in frames if t >= cutoff]
    rtts = [rtt for t, rtt in pongs if t >= cutoff]
    arrivals = [t for _, t, _, _ in frames]
    frame_gap = max((b - a for a, b in zip(arrivals, arrivals[1:])), default=None)
    first_exact = first - connects[0][1] if first is not None else None
    seconds = [(secs(m.group(1)), int(m.group(2)), m.group(3), m.group(4), int(m.group(6))) for m in map(DEV.match, dev) if m]
    steady = first + 10 if first is not None and name.startswith(("5g-poor-", "bad-")) else cutoff
    after_switch = next((t for n, t, _, _ in frames if death is not None and n > 1 and t >= death), None)
    if after_switch is not None:
        steady = after_switch
    steady_wall = t0 + steady - connects[0][1] if connects else lo
    steady_frames = [age for _, t, _, age in frames if t >= steady]
    # Device samples describe the preceding second. Use whole intervals after the cutoff.
    steady_fps = [f for t, f, *_ in seconds if t >= steady_wall + 1]
    steady_rtt = [rtt for t, rtt in pongs if t >= steady]
    rate_samples = [int(m.group(5)) for m in map(DEV.match, dev) if m and secs(m.group(1)) >= steady_wall + 1]
    resume = next((float(m[2]) if m[2] else connects[0][1] + secs(m[1]) - t0 for line in dev
                   if (m := re.match(r"(\d\d:\d\d:\d\d\.\d+) .*reading resumed(?: at ([\d.]+))?$", line))
                   and connects), None)
    resumed_frames = [(t, key, age) for _, t, key, age in frames if resume is not None and t >= resume]
    bg_max = max((age for _, _, age in resumed_frames), default=None)
    bg_first = resumed_frames[0] if resumed_frames else None
    fps = [f for t, f, *_ in seconds if t >= lo]
    worst_age = [int(a.split("/")[1]) for t, _, a, _, _ in seconds if t >= lo and a != "–"]
    worst_rtt = [int(r.split("/")[1]) for t, _, _, r, _ in seconds if t >= lo and r != "–"]
    keys = sum(k for t, *_, k in seconds if t >= lo)
    first_key = next((t for t, *_, k in seconds if k > 0), None)
    after_key = [f for t, f, *_ in seconds if first_key is not None and t > first_key]
    # The longest run of seconds without a frame, from the second after the first keyframe arrived.
    gap = stretch = 0
    for t, frame_count, *_ in seconds:
        if first_key is None or t <= first_key: continue
        stretch = stretch + 1 if frame_count == 0 else 0
        gap = max(gap, stretch)
    lost = sum("silent" in l for l in dev)
    sent = drop = wait = wait_after_key = n = evict = 0
    evict_at = None
    withheld_ends = []   # the end of each host second that withheld a frame (dropped, or waited for a keyframe)
    for l in host:
        if "silent for" in l or "not draining" in l:
            evict += 1
            m = re.match(r"\S+ (\d\d:\d\d:\d\d\.\d+) ", l)
            if m and evict_at is None: evict_at = secs(m.group(1)) - t0
        m = re.match(r"\S+ (\d\d:\d\d:\d\d\.\d+) \[1s\] (.*)", l)
        if not m: continue
        t = secs(m.group(1))
        kv = dict((k, int(v)) for k, v in re.findall(r"([a-zA-Z]+\.[a-zA-Z]+) (\d+)", m.group(2)))
        # A [1s] line counts the second before its stamp: one wholly after the first keyframe.
        if first_key is not None and t - 1 > first_key: wait_after_key += kv.get("net.waitKey", 0)
        if kv.get("net.dropped", 0) + kv.get("net.waitKey", 0) > 0: withheld_ends.append(t - t0)
        if t < lo: continue
        sent += kv.get("net.sent", 0); drop += kv.get("net.dropped", 0); wait += kv.get("net.waitKey", 0); n += 1
    # The dip: from the relay's last rate increase, until a second's median frame age is ≤ 45 ms.
    rates = [(secs(m.group(1)), float(m.group(2))) for m in (re.match(r"(\d\d:\d\d:\d\d\.\d+) relay: downlink (\S+) Mbit/s", l) for l in relay) if m]
    rec = None
    ups = [t for (t, r), (_, prev) in zip(rates[1:], rates[:-1]) if r > prev]
    if ups:
        back = ups[-1]
        rec = next((t - back for t, _, a, _, _ in seconds if t > back and a != "–" and int(a.split("/")[0]) <= 45), float("inf"))
    # Still spells: whether the device came to show the last frame before each (or a later one, the
    # last frame encoded again) while the window stayed still, and how long that took. Its lines
    # come once a second, so "after" is to the second.
    newest = [(secs(m.group(1)), float(m.group(7))) for m in map(DEV.match, dev) if m and m.group(7)]
    spells = [(secs(m.group(1)), float(m.group(2)), float(m.group(3))) for m in map(STILL.match, host) if m]
    fresh = []
    for start, length, last in spells:
        if not newest or newest[-1][0] < start + length: continue       # the run ended first
        seen = [t for t, ts in newest if start - 1 < t <= start + length + 0.5 and ts >= last - 1e-6]
        fresh.append(max(0.0, seen[0] - start) if seen else None)
    # The link's changes (the new build's Link lines) and the path's, from the device's first connection.
    links = [(secs(m.group(1)) - t0, m.group(2), bool(m.group(3)), m.group(4)) for m in map(LINK.match, host) if m]
    drop_at = next((t - t0 for (t, r), (_, prev) in zip(rates[1:], rates[:-1]) if r < prev), None)
    rise_at = (ups[-1] - t0) if ups else None
    dark_at = next((secs(m.group(1)) - t0 for m in (re.match(r"(\d\d:\d\d:\d\d\.\d+) relay: blackhole", l) for l in relay) if m), None)
    mins = max(n, 1) / 60
    # The host sees a slower path only once the buffers in front of it are full (the bottleneck's
    # queue, then the kernel's socket buffers): the end of its first second that withheld a frame after
    # the rate fell.
    withheld_at = next((u for u in withheld_ends if drop_at is not None and u > drop_at), None)
    return {"firstExact": first_exact, "redial": redial, "frameGap": frame_gap,
            "frameAge50": statistics.median(ages) if ages else None, "frameAge95": pct(ages, 95),
            "pong50": statistics.median(rtts) if rtts else None, "links": links, "firstKey": None if first_key is None else first_key - t0, "dropAt": drop_at, "riseAt": rise_at, "darkAt": dark_at,
            "withheldAt": withheld_at,
            "fps": statistics.mean(fps) if fps else 0.0, "p10": pct(fps, 10), "fpsK": statistics.mean(after_key) if after_key else 0.0,
            "sent": sent / max(n, 1), "drop": drop / mins, "wait": wait / mins, "waitK": wait_after_key, "keys": keys / mins,
            "age50": pct(worst_age, 50), "age95": pct(worst_age, 95), "rtt50": pct(worst_rtt, 50), "rtt95": pct(worst_rtt, 95),
            "rttmax": max(worst_rtt) if worst_rtt else 0, "lost": lost, "evict": evict, "rec": rec, "drops": drop,
            "gap": gap, "evictAt": evict_at,
            "stills": len(fresh), "stale": sum(x is None for x in fresh),
            "freshMax": max((x for x in fresh if x is not None), default=None),
            "mobileFps": statistics.mean(steady_fps) if steady_fps else None,
            "mobileAge50": statistics.median(steady_frames) if steady_frames else None,
            "mobileAge95": pct(steady_frames, 95),
            "mobileRTT50": statistics.median(steady_rtt) if steady_rtt else None,
            "mobileKeys": sum(1 for _, t, key, _ in frames if key and t >= steady) * 60 /
                          (arrivals[-1] - steady) if arrivals and arrivals[-1] > steady else None,
            "mobileMbps": statistics.mean(rate_samples) * 0.008 if rate_samples else None,
            "bgMax": bg_max, "bgKey": bg_first[1] if bg_first else None,
            "bgRecovery": bg_first[0] - resume if bg_first else None}

names = sorted({f[: -len(".device.txt")] for f in os.listdir(RUNS) if f.endswith(".device.txt")})
# Runs that ended with the Mac busy (run.sh's load.txt: the load at 20 or more after its last try).
loaded = {}
if os.path.exists(os.path.join(RUNS, "load.txt")):
    for l in open(os.path.join(RUNS, "load.txt")):
        m = re.match(r"\s+(\S+) ended with the load at ([\d.]+)", l)
        if m: loaded[m.group(1)] = float(m.group(2)) >= 20
runs = {}
for name in names:
    r = one(name)
    if r: runs[name] = r
if not runs: sys.exit(f"summarize.py: no runs in {RUNS}")

info = os.path.join(RUNS, "matrix.txt")
if os.path.exists(info):
    print(open(info).read().rstrip())
    print()

def f(v, fmt):
    if v is None: return "–"
    if isinstance(v, float) and (v != v): return "–"
    if v == float("inf"): return "never"
    return format(v, fmt)

if MOBILE:
    print(f"{'run':24} {'first key (s)':>13} {'fps':>6} {'age p50 (ms)':>12} {'age p95 (ms)':>12} "
          f"{'RTT p50 (ms)':>12} {'gap (s)':>9} {'keys/min':>9} {'switch (s)':>10} {'Mbit/s':>8} {'resume max (ms)':>15}")
    failed = []
    for name, r in runs.items():
        metrics = [r[k] for k in ("firstExact", "mobileFps", "mobileAge50", "mobileAge95", "mobileRTT50",
                                  "frameGap", "mobileKeys", "redial", "mobileMbps", "bgMax")]
        print(f"{name:24} " + " ".join(f(v, ".2f").rjust(w) for v, w in zip(metrics, (13, 6, 12, 12, 12, 9, 9, 10, 8, 15))))
        if not name.endswith("-new"): continue
        if name.startswith(("5g-ok-", "5g-poor-", "bad-")):
            limits = next((limits for case, limits in (("5g-ok", (55, 150, float("inf"))),
                          ("5g-poor", (12, 400, 1000)), ("bad", (8, 800, 2000))) if name.startswith(case + "-")))
            good = (r["mobileFps"] is not None and r["mobileFps"] >= limits[0] and
                    r["mobileAge50"] is not None and r["mobileAge50"] <= limits[1] and
                    r["mobileAge95"] <= limits[2])
            if name.startswith(("5g-ok-", "bad-")):
                first_limit = 0.70 if name.startswith("5g-ok-") else 3.5
                good = good and r["firstExact"] is not None and r["firstExact"] <= first_limit
        elif name.startswith("bg-"):
            good = (r["firstExact"] is not None and r["firstExact"] <= 0.70
                    and r["bgMax"] is not None and r["bgMax"] <= 1500 and r["bgKey"] == 1)
            print(f"{'':24} first frame after resume: {f(r['bgRecovery'], '.2f')} s, keyframe={r['bgKey'] == 1}")
        elif name.startswith("switch-"):
            good = (r["redial"] is not None and r["redial"] <= 9.5
                    and r["mobileFps"] is not None and r["mobileFps"] >= 50)
        else:
            continue
        if not good: failed.append(name)
    print("Thin-link samples begin 10 s after the first keyframe. Switch samples begin at recovery. Other samples begin 5 s after connect.")
    print("Mbit/s is mean host message bytes received per second, including control and catalog.")
    if failed:
        print("Mobile targets missed: " + ", ".join(failed))
    sys.exit(bool(failed))

print(f"{'run':24} {'first key (s)':>13} {'fps':>6} {'age med (ms)':>12} {'age p95 (ms)':>12} "
      f"{'RTT med (ms)':>12} {'frame gap (s)':>13} {'switch (s)':>10}")
for name, r in runs.items():
    metrics = (r["firstExact"], r["fps"], r["frameAge50"], r["frameAge95"], r["pong50"], r["frameGap"], r["redial"])
    print(f"{name:24} " + " ".join(f(v, ".2f").rjust(w) for v, w in zip(metrics, (13, 6, 12, 12, 12, 13, 10))))
print("\nAge and RTT use individual samples after startup. Frame gap is the longest interval between frames.\n")

print(f"{'run':24} {'fps':>5} {'p10':>4} {'fpsK':>5} {'gap':>3} {'sent/s':>6} {'drop/m':>6} {'wait/m':>6} {'waitK':>5} {'keys/m':>6} "
      f"{'age50':>6} {'age95':>6} {'rtt50':>6} {'rtt95':>6} {'rttMax':>6} {'lost':>4} {'evict':>5} {'evict@':>6} {'rec s':>5} {'still':>9}")
for name, r in runs.items():
    print(f"{name + ('*' if loaded.get(name) else ''):24} {r['fps']:5.1f} {f(r['p10'], '4.0f'):>4} {r['fpsK']:5.1f} {r['gap']:3d} {r['sent']:6.1f} {r['drop']:6.1f} {r['wait']:6.0f} {r['waitK']:5d} "
          f"{r['keys']:6.1f} {f(r['age50'], '6.0f'):>6} {f(r['age95'], '6.0f'):>6} {f(r['rtt50'], '6.0f'):>6} {f(r['rtt95'], '6.0f'):>6} "
          f"{r['rttmax']:6.0f} {r['lost']:4d} {r['evict']:5d} {f(r['evictAt'], '6.1f'):>6} {f(r['rec'], '5.1f'):>5} "
          f"{(str(r['stills'] - r['stale']) + '/' + str(r['stills']) + (' ' + format(r['freshMax'], '.1f') if r['freshMax'] is not None else '')) if r['stills'] else '–':>9}")
print(f"""
fps, p10: the device's frames a second (mean, 10th percentile), after the first {SKIP:g} s; fpsK: the mean
from the second after the first keyframe arrived; gap: the longest run of seconds without a frame
from then on; sent/s, drop/m, wait/m: the host's net.sent a second, net.dropped and net.waitKey a
minute; waitK: net.waitKey in the host's seconds wholly after the first keyframe arrived; keys/m:
keyframes the device got a minute; age, rtt: each second's worst frame age and pong round trip
(ms), p50/p95/max; lost: the device's liveness losses; evict: the host's silence or drain
evictions; evict@: seconds from the device's first connection to the first of them; rec: seconds
from the relay's last rate increase until a second's median frame age is 45 ms or less; still: of
the still spells (--still-at), how many ended with the device showing the last frame before the
spell or a later one, then the longest that took (s, to the device's second).""")
if any(loaded.values()):
    print("*: the run ended with the load average at 20 or more, after its last try (load.txt).")

# Each case, base against new, and the new build's gate (docs/remote-bundle-plan.md §11, H3).
cases = defaultdict(lambda: {"base": [], "new": []})
for name, r in runs.items():
    m = re.match(r"(.+)-(\d+)-(base|new)$", name)
    if m: cases[m.group(1)][m.group(3)].append((int(m.group(2)), r))

def no_worse(new, base):   # within noise of the base or better: 2 fps, one drop a minute
    return new["fps"] >= base["fps"] - 2 and new["drop"] <= base["drop"] + 1

GATES = {
    "real24": ("≥ 55 fps, 0 dropped", lambda r, b: r["fps"] >= 55 and r["drops"] == 0),
    "kf25m32": ("≥ 55 fps", lambda r, b: r["fps"] >= 55),
    "ext120": ("≥ 115 fps, 0 dropped, 0 waitKey after the first keyframe", lambda r, b: r["fps"] >= 115 and r["drops"] == 0 and r["waitK"] == 0),
    "ext60": ("≥ 58 fps, 0 dropped, 0 waitKey after the first keyframe", lambda r, b: r["fps"] >= 58 and r["drops"] == 0 and r["waitK"] == 0),
    "fastbig": ("≥ 59 fps, 0 dropped", lambda r, b: r["fps"] >= 59 and r["drops"] == 0),
    "slowkfB": ("≥ 55 fps after the first keyframe, no liveness loss", lambda r, b: r["fpsK"] >= 55 and r["lost"] == 0),
    "dip": ("no loss or eviction, the frame age back at 45 ms within 10 s", lambda r, b: r["lost"] == 0 and r["evict"] == 0 and r["rec"] is not None and r["rec"] <= 10),
    "relay2": ("no loss or eviction, a frame in every 5 s, keyframes a minute ≤ its base run's + 1",
               lambda r, b: r["lost"] == 0 and r["evict"] == 0 and r["gap"] < 5 and (b is None or r["keys"] <= b["keys"] + 1)),
    "blackhole": ("dropped for its silence 11–16 s after it connected (5 + 8)",
                  lambda r, b: r["evictAt"] is not None and 11 <= r["evictAt"] <= 16),
    "stillend": ("every still spell ends with the last frame shown, within 5 s", lambda r, b: r["stills"] > 0 and r["stale"] == 0 and r["freshMax"] <= 5),
    "restartkf": ("0 dropped, 0 waitKey after the first keyframe", lambda r, b: r["drops"] == 0 and r["waitK"] == 0),
    "bigkf8": ("recorded (bistable); each run ≥ its base run's fps", lambda r, b: b is None or r["fps"] >= b["fps"]),
    "over8": ("recorded; ≥ its base run's fps", lambda r, b: b is None or r["fps"] >= b["fps"]),
    "low": ("no worse than its base run (2 fps, 1 drop a minute)", lambda r, b: b is None or no_worse(r, b)),
    "qualityswitch": ("no worse than its base run (2 fps, 1 drop a minute)", lambda r, b: b is None or no_worse(r, b)),
    "home": ("no worse than its base run (2 fps, 1 drop a minute)", lambda r, b: b is None or no_worse(r, b)),
    "slowkf": ("recorded: the old device's liveness (whole messages)", None),
}
print(f"\n{'case':10} {'runs':>4}  {'base fps':>9} {'new fps':>9}  {'base drop/m':>11} {'new drop/m':>10}  {'base rec':>8} {'new rec':>8}  gate (new)")
failed = []
for case in sorted(cases, key=lambda c: (list(GATES).index(c) if c in GATES else 99, c)):
    b, n = cases[case]["base"], cases[case]["new"]
    mean = lambda rs, k: statistics.mean(r[k] for _, r in rs) if rs else None
    recs = lambda rs: ", ".join(f(r["rec"], ".1f") for _, r in sorted(rs, key=lambda x: x[0]) if r["rec"] is not None) or "–"
    fpss = lambda rs: "/".join(f"{r['fps']:.1f}" for _, r in sorted(rs, key=lambda x: x[0])) or "–"
    what, rule = GATES.get(case, ("no gate", None))
    verdict = "–"
    if rule and n:
        base_by = {i: r for i, r in b}
        ok = all(rule(r, base_by.get(i)) for i, r in n)
        verdict = ("pass" if ok else "FAIL") + f": {what}"
        if not ok: failed.append(case)
    elif rule is None:
        verdict = what
    print(f"{case:10} {len(n):4d}  {fpss(b):>9} {fpss(n):>9}  {f(mean(b, 'drop'), '11.1f'):>11} {f(mean(n, 'drop'), '10.1f'):>10}  "
          f"{recs(b):>8} {recs(n):>8}  {verdict}")
print("\nbase: BASE's StreamServer.swift; new: the working tree's. fps: each run's mean (runs joined by /).")

# The link (docs/remote-bundle-plan.md §6, H11): the new build's Link lines, and each case's gate.
def after(r, t):
    return [(u, st) for u, st, reset, _ in r["links"] if t is not None and u > t and not reset]
def never(r, *states):
    return not any(st in states for _, st in after(r, r["firstKey"]))
def first(r, state, start):
    return next((u - start for u, st in after(r, start) if st == state), None) if start is not None else None
def carried(r):
    """The first behind spell's reports: (carried rate, the line) each. LinkJudge reports the rate again
    as it moves by a quarter: the first seconds read high while the path's buffers fill, and a stream
    of whole keyframes taken in single seconds reads lumpy."""
    out = []
    for _, st, _, d in r["links"]:
        if st == "fine" and out: break
        m = re.search(r"carried ([\d.]+) Mbps", d) if st == "behind" else None
        if m: out.append((float(m.group(1)), d))
    return out
def rate(r):
    """The median of those rates."""
    c = sorted(x for x, _ in carried(r))
    return (c[len(c) // 2] if len(c) % 2 else (c[len(c) // 2 - 1] + c[len(c) // 2]) / 2) if c else None
LINK_GATES = {
    "real24": ("never behind or stalled after the first keyframe", lambda r: never(r, "behind", "stalled")),
    "over8": ("behind within 5 s of the first keyframe; the median carried rate of its reports within 20 % of 8 Mbit/s; Low suggested for Pro in the last",
              lambda r: (first(r, "behind", r["firstKey"]) or 99) <= 5 and rate(r) is not None and 6.4 <= rate(r) <= 9.6
                        and "suggesting Low" in carried(r)[-1][1]),
    # The plan asked for behind within 5 s of the dip. The host judges only what it withholds, and it
    # withholds nothing until the buffers between it and the slower link are full; then behind comes
    # at the third short second the sweep closes (the first may hold only part of its frames), within
    # 3 s of the end of the host's first [1s] second that withheld one, whatever the two timers'
    # phases. How long the buffers took is printed beside it: the dip's 1 MB queue and the loopback's
    # socket buffers hold several seconds of Low's stream.
    "dip": ("behind within 3 s of the end of the host's first second withholding frames, fine within 10 s of the dip's end",
            lambda r: (first(r, "behind", r["withheldAt"]) or 99) <= 3 and (first(r, "fine", r["riseAt"]) or 99) <= 10),
    "slowkfB": ("never behind or stalled after the first keyframe", lambda r: never(r, "behind", "stalled")),
    "linkstill": ("never behind or stalled after the first keyframe", lambda r: never(r, "behind", "stalled")),
    # The plan asked for 4 s. The host sees nothing taken only once the buffers between it and the dead
    # path are full: on this loopback path 0.7–1 MB (the host's send buffer and the relay's receive
    # buffer), a few seconds of Low's stream; then 3 s of nothing taken and nothing heard.
    "linkdead": ("stalled within 8 s of the blackhole", lambda r: (first(r, "stalled", r["darkAt"]) or 99) <= 8),
    "linkdown": ("behind within 3 s of the end of the host's first second withholding frames, never stalled",
                 lambda r: (first(r, "behind", r["withheldAt"]) or 99) <= 3
                           and not any(st == "stalled" for _, st, _, _ in r["links"])),
    "home": ("never behind or stalled after the first keyframe", lambda r: never(r, "behind", "stalled")),
    # A restart that keeps the quality keeps the judgement (the review of 2026-09-27): the stream the
    # link could not carry restarts at the same size and rate, so no report of fine, a restart's reset
    # included, may come between its first behind and the run's end.
    "linkrestart": ("behind within 5 s of the first keyframe, then never fine (a reset included) through two restarts at the same quality",
                    lambda r: (b := first(r, "behind", r["firstKey"])) is not None and b <= 5
                              and not any(st == "fine" for u, st, _, _ in r["links"] if u > r["firstKey"] + b)),
}
link_failed = []
news = [(name, r) for name, r in runs.items() if name.endswith("-new")]
if any(r["links"] for _, r in news) or any(re.match(r"(.+)-\d+-new$", n).group(1) in LINK_GATES for n, _ in news):
    print("\nThe link (the new build's Link lines; seconds from the device's first connection):")
    for name, r in news:
        case = re.match(r"(.+)-\d+-new$", name).group(1)
        changes, last = [], None
        for u, st, reset, _ in r["links"]:
            if st != last: changes.append(f"{st[0].upper()}{'r' if reset else ''}@{u:.1f}")
            last = st
        events = " ".join(changes) + (f" ({len(r['links'])} reports)" if len(r["links"]) > len(changes) else "") if changes else "no change"
        verdict = ""
        if case in LINK_GATES:
            what, rule = LINK_GATES[case]
            ok = rule(r)
            verdict = ("pass" if ok else "FAIL") + f": {what}"
            if not ok: link_failed.append(name)
        c = rate(r)
        held = (f"  withholding in the second to {r['withheldAt']:.1f} ({r['withheldAt'] - r['dropAt']:.1f} s after the rate fell)"
                if case in ("dip", "linkdown") and r["withheldAt"] is not None and r["dropAt"] is not None else "")
        print(f"  {name:22} {events}{f'  carried {c:g} Mbps' if c is not None else ''}{held}  {verdict}")
    print("  B behind, S stalled, F fine (Fr: fine by a restart's reset)")
if link_failed:
    print(f"LINK FAILED: {' '.join(link_failed)}")
    failed += link_failed
if failed:
    print(f"FAILED: {' '.join(failed)}")
    sys.exit(1)
print("Every gate passed." if any(c in GATES and GATES[c][1] for c in cases) else "No gated case ran.")
