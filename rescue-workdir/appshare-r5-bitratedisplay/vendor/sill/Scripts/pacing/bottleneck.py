#!/usr/bin/env python3
"""The pacing harness's path between its device and its host: a downlink bottleneck with a rate
(Mbit/s, optionally changing over time) and a buffer of Q bytes in front of it, plus an ordered
propagation delay each way. A variant of Scripts/sillrelay.py, which paces reads with a 64 KB
receive buffer and so has no deep bottleneck queue; the Python standard library only.

The link keeps a virtual clock: while data waits, chunks go back to back at the rate, and a late
wake-up (the relay descheduled, a timer that fires late) is made up at once instead of being lost
from the rate. The investigation's relay slept once per 16 KB chunk, so every late wake-up was a
pause of the link: at 600 Mbit/s (4,600 chunks a second) that made the Extreme cases a path with
random stalls (on 2026-09-26, ext120 on the base build ran at 7-120 fps from run to run; with the
clock, 119-120 fps and 8.6 drops a minute every time, the figure the plan's critique measured).

usage: bottleneck.py --listen PORT --to HOST:PORT --rate-mbps R --delay-ms D [--queue-bytes Q]
                     [--rate-at T:R,T:R...] [--blackhole-at T] [--jitter-ms J] [--loss P]
  --rate-mbps R     downlink (host → device) bottleneck rate
  --delay-ms D      round trip added: D/2 each way
  --queue-bytes Q   the bottleneck's buffer (a cellular cell's per-device queue); the relay stops
                    reading from the host while Q bytes wait, so the host's TCP backs up behind it
  --rate-at         T seconds after the relay started, the rate becomes R (a cellular dip: 20:0.5,35:8);
                    a rate of 0 stops the downlink alone: the device's pings still reach the host
  --blackhole-at T  at T seconds, existing connections go dark in both directions without EOF;
                    fresh connections cross the same profile
  --jitter-ms J     uniform jitter of ±J/2 ms per chunk, in each direction
  --loss P          per-1448-byte segment loss probability (e.g. 0.01); a chunk with any loss
                    arrives one RTT (D + J) late, holding later chunks in order
The uplink is unshaped. Repairs that overlap merge. TCP congestion control is not simulated.
Prints one line per connection and per rate change."""
import asyncio, math, random, socket, sys, time
from collections import deque

def opt(name, default=None):
    a = sys.argv
    if name in a: return a[a.index(name) + 1]
    return default

LISTEN = int(opt("--listen", "0"))
HOST, _, PORT = opt("--to").rpartition(":")
PORT = int(PORT)
RATE = float(opt("--rate-mbps", "8").replace("none", "inf"))
HALF = float(opt("--delay-ms", "70")) / 2000.0
JITTER = float(opt("--jitter-ms", "0")) / 1000.0
LOSS = float(opt("--loss", "0"))
RNG = random.Random(int(opt("--seed", "1")))
REPAIR = 2 * HALF + JITTER
QUEUE = int(opt("--queue-bytes", "262144"))
SCHEDULE = [(float(t), float(r)) for t, r in (p.split(":") for p in opt("--rate-at", "").split(",") if p)]
BLACKHOLE = float(opt("--blackhole-at", "-1"))
T0 = time.monotonic()

def blackholed():
    return BLACKHOLE >= 0 and time.monotonic() - T0 >= BLACKHOLE

def rate_now():
    r = RATE
    for t, v in SCHEDULE:
        if time.monotonic() - T0 >= t: r = v
    return r

def stamp():
    t = time.time()
    return time.strftime("%H:%M:%S", time.localtime(t)) + ".%03d" % int((t % 1) * 1000)

def arrival(sent, size, previous):
    delay = max(0, HALF + RNG.uniform(-JITTER / 2, JITTER / 2))
    segments = math.ceil(size / 1448)
    repair = REPAIR if LOSS and RNG.random() < 1 - (1 - LOSS) ** segments else 0
    return max(previous, sent + delay + repair)


COUNT = 0

async def handle(dev_reader, dev_writer):
    global COUNT
    COUNT += 1
    n = COUNT
    dies = BLACKHOLE >= 0 and not blackholed()

    def dark():
        return dies and blackholed()

    async def wait_if_dark():
        if dark():
            await asyncio.Future()

    try:
        # A 64 KB receive buffer is asked for before connecting, but macOS autotunes a loopback
        # socket's buffers whatever SO_RCVBUF says (2026-09-27: 64 KB asked, 340-590 KB held, set
        # before connecting or after). So besides the bottleneck's own queue this path holds the
        # host's send buffer (about 380 KB here) and the relay's receive buffer, 0.7-1 MB in all
        # that the host's pacing never sees, as on a real path it never sees the kernel's send
        # buffer or the network's queue.
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 65536)
        s.setblocking(False)
        await asyncio.get_running_loop().sock_connect(s, (HOST, PORT))
        host_reader, host_writer = await asyncio.open_connection(sock=s)
    except OSError as e:
        print(f"{stamp()} relay #{n}: host unreachable: {e}", flush=True); dev_writer.close(); return
    print(f"{stamp()} relay #{n}: open", flush=True)
    done = asyncio.Event()
    queue, queued = deque(), [0]           # the bottleneck's buffer
    space, data_ready = asyncio.Event(), asyncio.Event()
    space.set()
    line = deque()                         # (due, chunk) after the bottleneck: propagation
    line_ready = asyncio.Event()
    stats = {"down": 0, "up": 0}

    async def fill():                      # host → bottleneck buffer, while it has room
        try:
            while True:
                while queued[0] >= QUEUE:
                    space.clear(); await space.wait()
                await wait_if_dark()
                data = await host_reader.read(16384)
                if not data: break
                queue.append(data); queued[0] += len(data); data_ready.set()
        except (ConnectionError, OSError):
            pass
        queue.append(b""); data_ready.set()

    downstream_ready = asyncio.Event()
    downstream_ready.set()

    async def serialize():                 # the bottleneck: one chunk at a time at the rate
        free = time.monotonic()            # a virtual clock: when the link is done with what it sent
        previous = 0.0
        while True:
            if not queue:
                while not queue:
                    data_ready.clear(); await data_ready.wait()
                free = max(free, time.monotonic())      # the link was idle until this arrived
            await wait_if_dark()
            await downstream_ready.wait()
            chunk = queue[0]
            if not chunk:
                line.append((max(previous, time.monotonic() + HALF), b"")); line_ready.set(); return
            r = rate_now()
            if r <= 0:
                await asyncio.sleep(0.05); free = time.monotonic(); continue
            # Back to back while data waits: a late wake-up (the relay descheduled) is made up at
            # once, as a real link would have kept sending, rather than lost from the rate.
            if math.isinf(r):
                free = time.monotonic()
            else:
                free = max(free, time.monotonic() - 0.25)
                free += len(chunk) * 8 / (r * 1e6)
            wait = free - time.monotonic()
            if wait > 0.001: await asyncio.sleep(wait)
            queue.popleft(); queued[0] -= len(chunk); space.set()
            previous = arrival(free, len(chunk), previous)
            line.append((previous, chunk)); line_ready.set()

    async def deliver():                   # propagation, then the device
        while True:
            while not line:
                line_ready.clear(); await line_ready.wait()
            due, chunk = line[0]
            w = due - time.monotonic()
            if w > 0: await asyncio.sleep(w)
            await wait_if_dark()
            line.popleft()
            if not chunk: break
            try:
                dev_writer.write(chunk)
                downstream_ready.clear()
                await dev_writer.drain()
                downstream_ready.set()
                stats["down"] += len(chunk)
            except (ConnectionError, OSError):
                break
        done.set()

    up = deque()
    up_ready = asyncio.Event()

    async def fill_up():
        previous = 0.0
        try:
            while True:
                await wait_if_dark()
                data = await dev_reader.read(16384)
                if not data: break
                previous = arrival(time.monotonic(), len(data), previous)
                up.append((previous, data))
                up_ready.set()
        except (ConnectionError, OSError):
            pass
        up.append((max(previous, time.monotonic() + HALF), b""))
        up_ready.set()

    async def uplink():
        while True:
            while not up:
                up_ready.clear(); await up_ready.wait()
            due, data = up[0]
            wait = due - time.monotonic()
            if wait > 0: await asyncio.sleep(wait)
            await wait_if_dark()
            up.popleft()
            if not data: break
            try:
                host_writer.write(data); await host_writer.drain(); stats["up"] += len(data)
            except (ConnectionError, OSError):
                break
        done.set()

    tasks = [asyncio.ensure_future(t()) for t in (fill, serialize, deliver, fill_up, uplink)]
    await done.wait()
    for t in tasks: t.cancel()
    for w in (dev_writer, host_writer):
        try: w.close()
        except (ConnectionError, OSError): pass
    print(f"{stamp()} relay #{n}: closed (down {stats['down']} B, up {stats['up']} B)", flush=True)

async def announce_rates():
    last = None
    dark = False
    while True:
        r = rate_now()
        if r != last:
            print(f"{stamp()} relay: downlink {r:g} Mbit/s", flush=True); last = r
        if blackholed() and not dark:
            print(f"{stamp()} relay: blackhole both ways at {T0 + BLACKHOLE:.6f}", flush=True); dark = True
        await asyncio.sleep(0.2)

async def main():
    server = await asyncio.start_server(handle, "127.0.0.1", LISTEN)
    port = server.sockets[0].getsockname()[1]
    print(f"{stamp()} bottleneck listening on 127.0.0.1:{port} → {HOST}:{PORT}, {RATE:g} Mbit/s, +{HALF*2000:g} ms RTT, ±{JITTER*1000:g} ms jitter, {LOSS*100:g}% loss, queue {QUEUE} B", flush=True)
    asyncio.ensure_future(announce_rates())
    async with server:
        await server.serve_forever()

try:
    asyncio.run(main())
except KeyboardInterrupt:
    pass
