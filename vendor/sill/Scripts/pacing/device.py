#!/usr/bin/env python3
"""The pacing harness's device: what the iPad's StreamClient does on a remote session, minus the
pixels. TLS 1.3 with a client certificate and ALPN appshare/1 (or plain TCP with --plain) to
127.0.0.1:PORT.
- reads every message;
- pings every 0.25 s (8-byte monotonic stamp, echoed by the host as a pong);
- closes a one-second window each second: fps, frame age median/max, rtt median/max, sent to the
  host as ClientStats (kind 12, device "harness") and printed here with the bytes that arrived, the
  keyframes among the frames and the stamp of the newest frame it has (across reconnects: what its
  screen shows, which summarize.py compares with the host's last frame before a still spell);
- the device's liveness rule (StreamClient.checkLiveness), checked at each ping: nothing for
  max(6 s, 4 × the worst rtt of the last second that had a pong) → "connection silent … lost".
  By default "nothing" means no message completed (the device before MessageReader, which stamped
  only whole headers and payloads); with --liveness-bytes, no byte arrived (MessageReader: every
  piece of at most 256 KB counts). With --reconnect it dials again 3 s later (the automatic
  remote dial).
The key and certificate are made on first use with /usr/bin/openssl in $PACING_OUT (run.py sets
it; default the repository's .build/pacing), never in the repository.
With --audio it plays the Mac's sound (docs/audio-plan.md H6): its hello, the first message, lists
"aac-eld", and each second's line adds the kind 43 packets that came and their age (arrival minus stamp,
median/max: the host runs on this Mac, so one clock), and the seq gaps.
usage: device.py PORT [--seconds S] [--plain] [--reconnect] [--liveness-bytes] [--audio]
                 [--pause-read-at T:D] [--pick-on-list] [--pick-delay S]
                 [--catalog-counts THUMBS:ICONS:LISTS] [--tag NAME]"""
import asyncio, fcntl, json, os, ssl, struct, subprocess, sys, time

def opt(name, default=None):
    a = sys.argv
    return a[a.index(name) + 1] if name in a else default

PORT = int(sys.argv[1])
SECONDS = float(opt("--seconds", "60"))
PLAIN = "--plain" in sys.argv
RECONNECT = "--reconnect" in sys.argv
RETRY_DELAY = float(opt("--retry-delay", "3"))
TAG = opt("--tag", "dev")
BYTES_LIVENESS = "--liveness-bytes" in sys.argv
PAUSE = tuple(map(float, opt("--pause-read-at", "").split(":"))) if "--pause-read-at" in sys.argv else None
AUDIO = "--audio" in sys.argv
CREDIT = "--viewer-credit" in sys.argv
PICK_ON_LIST = "--pick-on-list" in sys.argv
PICK_DELAY = float(opt("--pick-delay", "0"))
CATALOG_COUNTS = tuple(map(int, opt("--catalog-counts", "").split(":"))) if "--catalog-counts" in sys.argv else None
LEGACY_CREDIT = "--legacy-credit-reader" in sys.argv
NEWEST = [0.0]      # the newest frame's stamp (the header's), across sessions
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.environ.get("PACING_OUT") or os.path.join(HERE, "..", "..", ".build", "pacing")
KEY, CERT = os.path.join(OUT, "devkey.pem"), os.path.join(OUT, "devcert.pem")

def stamp():
    t = time.time()
    return time.strftime("%H:%M:%S", time.localtime(t)) + ".%03d" % int((t % 1) * 1000)

def say(s): print(f"{stamp()} {TAG}: {s}", flush=True)

def context():
    os.makedirs(OUT, exist_ok=True)
    # A fresh paired run may start both TLS clients before either has a fixture.
    with open(os.path.join(OUT, "device-identity.lock"), "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not os.path.exists(CERT):
            subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", KEY], check=True, capture_output=True)
            subprocess.run(["/usr/bin/openssl", "req", "-x509", "-new", "-key", KEY, "-subj", "/CN=harness", "-days", "30", "-out", CERT], check=True, capture_output=True)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.minimum_version = ctx.maximum_version = ssl.TLSVersion.TLSv1_3
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.load_cert_chain(CERT, KEY)
    ctx.set_alpn_protocols(["appshare/1"])
    return ctx

def msg(kind, payload=b""):
    return struct.pack(">BdBI", kind, time.time(), 0, len(payload)) + payload

def medmax(xs):
    if not xs: return None
    s = sorted(xs)
    return (int(round(s[len(s) // 2])), int(round(s[-1])))

async def session(ctx, deadline, number):
    reader, writer = await asyncio.open_connection("127.0.0.1", PORT, ssl=None if PLAIN else ctx,
                                                   server_hostname=None if PLAIN else "appshare")
    say(f"connected {number} at {time.monotonic():.6f}")
    st = {"last": time.monotonic(), "worst": None, "frames": 0, "ages": [], "rtts": [], "bytes": 0,
          "keys": 0, "open": True, "why": None, "aud": 0, "aages": [], "next": {}, "gaps": 0}
    if AUDIO or CREDIT or PICK_ON_LIST or CATALOG_COUNTS:
        hello = {"appVersion": "0.6", "protocol": 1, "device": "harness"}
        if AUDIO: hello["audio"] = ["aac-eld"]
        if CREDIT: hello.update(compactQuality=1, viewerCredit=1)
        writer.write(msg(23, json.dumps(hello).encode()))

    credit_clock = None
    credit_offset = credit_sent = 0
    last_ack = 0.0
    credit_last_bytes_at = None
    recovery_floor = None
    wait_key = False
    has_picture = False
    waiting_since = None
    last_request = 0.0

    def ack(force=False):
        nonlocal credit_sent, last_ack
        now = time.monotonic()
        if force or (credit_offset != credit_sent and now - last_ack >= 0.025):
            writer.write(msg(208, struct.pack(">Q", credit_offset)))
            credit_sent, last_ack = credit_offset, now

    pick_task = None

    async def pick():
        if PICK_DELAY:
            await asyncio.sleep(PICK_DELAY)
        if credit_clock is not None:
            ack(force=True)
        writer.write(msg(6, b'{"desktop":{}}'))
        say(f"picked from window list at {time.monotonic():.6f}")

    async def read():
        nonlocal credit_clock, credit_offset, wait_key, has_picture, waiting_since, credit_last_bytes_at, recovery_floor
        nonlocal pick_task
        buf = bytearray()
        need = None   # (kind, ts, key, length) once a header is complete
        first_key = False
        catalog_bytes = 0
        catalog_counts = {3: 0, 4: 0, 5: 0}
        catalog_complete = False
        while st["open"]:
            data = await reader.read(262144)
            if not data: st["why"] = st["why"] or "host closed"; break
            st["bytes"] += len(data)
            if credit_clock is not None:
                now = time.monotonic()
                if has_picture and now - credit_last_bytes_at > 2:
                    recovery_floor = now - 1
                credit_last_bytes_at = now
                credit_offset += len(data)
                ack()
            if BYTES_LIVENESS: st["last"] = time.monotonic()      # any byte counts
            buf += data
            while True:
                if need is None:
                    if len(buf) < 14: break
                    kind, ts, key, n = struct.unpack(">BdBI", bytes(buf[:14])); del buf[:14]
                    need = (kind, ts, key, n)
                    st["last"] = time.monotonic()          # a header completed
                kind, ts, key, n = need
                if len(buf) < n: break
                payload = bytes(buf[:n]); del buf[:n]; need = None
                if n: st["last"] = time.monotonic()        # a payload completed
                now = time.monotonic()
                if kind == 208 and n == 0 and CREDIT and credit_clock is None:
                    credit_clock = now - ts
                    credit_last_bytes_at = now
                    ack(force=True)
                    say(f"credit enabled {number}")
                    credit_offset += len(buf)
                    continue
                if credit_clock is not None:
                    if kind == 11 and n == 8:
                        sent = struct.unpack(">d", payload)[0]
                        upper = now - ts
                        credit_clock = upper if sent - ts > credit_clock else min(credit_clock, upper)
                    ack(force=kind == 1 and key)
                    if kind == 1:
                        encoded_at = ts + credit_clock
                        stale = now - encoded_at > 1
                        after_gap = recovery_floor is None or encoded_at >= recovery_floor
                        if LEGACY_CREDIT:
                            if stale:
                                wait_key = True
                                say(f"discarded stale frame age {(time.time() - ts) * 1000:.3f}")
                                continue
                            if key: wait_key = False
                            if wait_key: continue
                        elif (key and after_gap
                              and (not has_picture or waiting_since is not None or not stale)):
                            has_picture, waiting_since, recovery_floor = True, None, None
                        else:
                            if not has_picture or stale or not after_gap:
                                if waiting_since is None: waiting_since = now
                            if waiting_since is not None: continue
                            recovery_floor = None
                if (PICK_ON_LIST or CATALOG_COUNTS) and not first_key:
                    if PICK_ON_LIST and kind == 2 and pick_task is None and json.loads(payload)["active"] == {"none": {}}:
                        say(f"received window list at {now:.6f}, {n + 14} bytes on wire")
                        pick_task = asyncio.create_task(pick())
                    if kind in (3, 4, 5):
                        catalog_bytes += n + 14
                    if kind == 1 and key:
                        first_key = True
                        say(f"deferred catalog bytes before first key: {catalog_bytes}")
                if CATALOG_COUNTS and kind in catalog_counts:
                    catalog_counts[kind] += 1
                    if catalog_counts[kind] == 1:
                        say(f"catalog kind {kind} at {now:.6f}")
                    if not catalog_complete and all(actual >= expected for actual, expected in zip(catalog_counts.values(), CATALOG_COUNTS)):
                        catalog_complete = True
                        say(f"catalog complete at {now:.6f}")
                if kind == 1:
                    st["frames"] += 1
                    NEWEST[0] = max(NEWEST[0], ts)
                    age = max(0.0, (time.time() - ts) * 1000)
                    st["ages"].append(age)
                    say(f"frame {number} at {time.monotonic():.6f} key {key} age {age:.3f}")
                    if key: st["keys"] += 1
                elif kind == 11 and len(payload) >= 8:
                    now = time.monotonic()
                    rtt = (now - struct.unpack(">d", payload[:8])[0]) * 1000
                    st["rtts"].append(rtt)
                    say(f"pong at {now:.6f} rtt {rtt:.3f}")
                elif kind == 43 and len(payload) >= 9 and payload[0] == 2:
                    epoch, seq, flags, count = struct.unpack(">HIBB", payload[1:9])
                    if epoch in st["next"] and st["next"][epoch] != seq: st["gaps"] += 1
                    st["next"][epoch] = seq + count
                    st["aud"] += count
                    st["aages"].append(max(0.0, (time.time() - ts) * 1000))
        st["open"] = False

    async def ping():
        nonlocal last_request
        while st["open"]:
            await asyncio.sleep(0.25)
            now = time.monotonic()
            limit = max(6.0, 4 * (st["worst"] or 0) / 1000)
            if st.get("paused"): continue
            if now - st["last"] > limit:
                say(f"connection silent for {int(now - st['last'])} s: lost")
                st["why"] = "liveness"; st["open"] = False; break
            ack()
            if waiting_since is not None and now - max(waiting_since, last_request) >= 1:
                writer.write(msg(44))
                last_request = now
            writer.write(msg(10, struct.pack(">d", time.monotonic())))

    async def window():
        opened = time.monotonic()
        while st["open"]:
            await asyncio.sleep(1)
            now = time.monotonic()
            fps = int(round(st["frames"] / (now - opened))); opened = now
            age, rtt = medmax(st["ages"]), medmax(st["rtts"])
            if rtt: st["worst"] = rtt[1]
            stats = {"fps": fps, "frameAgeMs": age[0] if age else -1, "rttMs": rtt[0] if rtt else -1,
                     "device": "harness", "frameAgeMaxMs": age[1] if age else -1, "rttMaxMs": rtt[1] if rtt else -1}
            if not st.get("paused"): writer.write(msg(12, json.dumps(stats).encode()))
            a = f"{age[0]}/{age[1]}" if age else "–"
            r = f"{rtt[0]}/{rtt[1]}" if rtt else "–"
            sound = ""
            if AUDIO:
                aa = medmax(st["aages"])
                sound = f"  aud {st['aud']:3d}  aage {(f'{aa[0]}/{aa[1]}' if aa else '–'):>11}  gaps {st['gaps']}"
            say(f"{fps:3d} fps  age {a:>11}  rtt {r:>11}  in {st['bytes'] // 1000:5d} kB  keys {st['keys']}  newest {NEWEST[0]:.3f}{sound}")
            st["frames"] = 0; st["ages"].clear(); st["rtts"].clear(); st["bytes"] = 0; st["keys"] = 0; st["aud"] = 0; st["aages"].clear()
            if time.monotonic() > deadline: st["why"] = "done"; st["open"] = False

    async def suspend(start, duration):
        await asyncio.sleep(start)
        st["paused"] = True
        writer.transport.pause_reading()
        say(f"reading suspended for {duration:g} s")
        await asyncio.sleep(duration)
        writer.transport.resume_reading()
        st["last"] = time.monotonic()
        st["paused"] = False
        say(f"reading resumed at {time.monotonic():.6f}")

    tasks = [asyncio.ensure_future(t()) for t in (read, ping, window)]
    if PAUSE and number == 1:
        tasks.append(asyncio.ensure_future(suspend(*PAUSE)))
    while st["open"]:
        await asyncio.sleep(0.05)
    for t in tasks: t.cancel()
    if pick_task is not None: pick_task.cancel()
    try: writer.close()
    except Exception: pass
    say(f"closed ({st['why']})")
    return st["why"]

async def main():
    ctx = None if PLAIN else context()
    deadline = time.monotonic() + SECONDS
    number = 0
    while time.monotonic() < deadline:
        number += 1
        try:
            why = await session(ctx, deadline, number)
        except (OSError, ssl.SSLError, asyncio.IncompleteReadError) as e:
            say(f"error: {e}"); why = "error"
        if why == "done" or not RECONNECT: break
        await asyncio.sleep(RETRY_DELAY)
    say(f"run ended at {time.monotonic():.6f}")

asyncio.run(main())
