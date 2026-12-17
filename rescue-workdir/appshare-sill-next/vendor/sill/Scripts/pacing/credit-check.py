#!/usr/bin/env python3
"""Check the real StreamServer's move credit and fallback with a built synthetic harness."""
import asyncio
import json
import os
from pathlib import Path
import re
import struct
import sys
import time

HEADER = struct.Struct(">BdBI")
DESKTOP = b'{"desktop":{}}'
HELLO = json.dumps({"protocol": 1, "device": "credit fixture", "viewerCredit": 1}).encode()
LEGACY_HELLO = json.dumps({"protocol": 1, "device": "legacy fixture"}).encode()
PROFILES = {
    "5G-ok": (20, 80, 20, 0.01),
    "bad": (2, 300, 100, 0.05),
    "80ms/2M": (2, 80, 0, 0),
    # The 130–200 ms ramp and the top of it. Delay is the shaped round trip.
    "150ms/2M": (2, 150, 0, 0),
    "200ms/2M": (2, 200, 0, 0),
    "lan": ("none", 0, 0, 0),
}
# Legacy viewers learn the grace from a reported RTT. Without one they stay at 4.5 s.
RTT_PROFILES = {"80ms/2M", "150ms/2M", "200ms/2M", "lan"}


def message(kind, payload=b""):
    return HEADER.pack(kind, time.time(), 0, len(payload)) + payload


async def read_message(reader):
    header = await reader.readexactly(HEADER.size)
    kind, _, key, size = HEADER.unpack(header)
    payload = await reader.readexactly(size)
    return kind, bool(key), HEADER.size + size, payload


def report_pong_rtt(writer, payload):
    sent, = struct.unpack(">d", payload)
    stats = {"fps": 0, "frameAgeMs": -1, "rttMs": round((time.monotonic() - sent) * 1000),
             "device": "legacy RTT fixture"}
    writer.write(message(12, json.dumps(stats).encode()))


async def credit_session(port, *, move=False, fallback=False, keep_open=False):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    opened = time.monotonic()
    deltas = 0
    try:
        writer.write(message(23, HELLO))
        offset = None
        probing = move
        while True:
            kind, key, wire_bytes, _ = await read_message(reader)
            if kind == 208:
                assert offset is None, "duplicate credit offer"
                offset = 0
            elif offset is not None:
                offset += wire_bytes
            if probing and kind == 18:
                assert offset is not None and offset >= 4300, "post-offer catalog bytes missing"
                probing = False
            if offset is not None and not probing and not fallback:
                writer.write(message(208, struct.pack(">Q", offset)))
            if kind == 1 and not key:
                assert offset is not None, "picture arrived without negotiated credit"
                elapsed = time.monotonic() - opened
                if fallback:
                    assert 2.8 <= elapsed <= 4.5, f"confirmation fallback took {elapsed:.2f} s"
                    return
                assert elapsed < 2, f"delta waited until fallback ({elapsed:.2f} s)"
                deltas += 1
                if deltas == 3:
                    return writer if keep_open else None
    finally:
        if not keep_open or deltas != 3:
            writer.close()
            await writer.wait_closed()


async def catalog_session(port, *, confirmed_away=False, pick_without_picture=False, credit=True,
                          icons=1, report_rtt=False, pick_after_idle_release=False):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    opened = time.monotonic()
    try:
        writer.write(message(23, HELLO if credit else LEGACY_HELLO))
        if report_rtt:
            writer.write(message(10, struct.pack(">d", time.monotonic())))
        kinds = set()
        expected = {3, 4, 5} if confirmed_away else {4, 5}
        offset = None
        picked_at = None
        received_icons = 0
        while received_icons < icons or not expected.issubset(kinds):
            kind, _, wire_bytes, payload = await read_message(reader)
            assert kind != 1, "the catalog fixture unexpectedly started video"
            if kind == 4:
                received_icons += 1
            if pick_after_idle_release and picked_at is None and kind in expected:
                # Queue the pick ahead of ACKing the first catalog batch.
                writer.write(message(6, DESKTOP))
                picked_at = time.monotonic()
            if report_rtt and kind == 11:
                report_pong_rtt(writer, payload)
            if kind == 208:
                offset = 0
            elif offset is not None:
                offset += wire_bytes
            if confirmed_away and credit:
                if kind in expected:
                    assert offset is not None, "away catalog bypassed negotiated credit"
                if offset is not None:
                    writer.write(message(208, struct.pack(">Q", offset)))
                    await writer.drain()
            if pick_without_picture and kind == 2 and picked_at is None:
                assert json.loads(payload)["active"] == {"none": {}}
                writer.write(message(6, DESKTOP))
                picked_at = time.monotonic()
            if pick_without_picture and kind in expected:
                assert picked_at is not None and time.monotonic() - picked_at >= 2.8, "catalog escaped before the capture fallback"
            kinds.add(kind)
        assert (208 in kinds) == credit, "unexpected catalog credit negotiation"
        if pick_after_idle_release:
            elapsed = time.monotonic() - picked_at
            assert 2.8 <= elapsed <= 3.7, f"released bulk finished {elapsed:.3f} s after the pick"
            print(f"{'credit' if credit else 'legacy'} idle bulk then pick without a picture: complete at +{elapsed:.3f} s")
            return elapsed
        elif pick_without_picture:
            elapsed = time.monotonic() - picked_at
            print(f"{'credit' if credit else 'legacy'} pick without a picture: all three kinds at {elapsed:.3f} s")
            return elapsed
        elif icons > 1:
            elapsed = time.monotonic() - opened
            print(f"{'credit' if credit else 'legacy'} RTT-scaled idle catalog: {icons} icons and all kinds "
                  f"at {elapsed:.3f} s")
            return elapsed
        elif confirmed_away:
            elapsed = time.monotonic() - opened
            print(f"confirmed away stopped catalog: all three kinds at {elapsed * 1000:.1f} ms")
            return elapsed
    finally:
        writer.close()
        await writer.wait_closed()


async def deferred_catalog_limit(port):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    try:
        writer.write(message(23, LEGACY_HELLO))
        while True:
            try:
                kind, _, _, _ = await asyncio.wait_for(read_message(reader), 1.25)
            except asyncio.IncompleteReadError:
                print("deferred catalog overflow: oversized queue closed before the idle grace")
                return
            assert kind not in (1, 3, 4, 5), "deferred fixture started sending before enforcing its cap"
    finally:
        writer.close()
        await writer.wait_closed()


async def first_key_session(port, *, idle_pick, label, credit=True, pick_delay=0, fast_catalog=False,
                            legacy_batch=False, report_rtt=False, pick_budget=None, catalog_limit=0):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    opened = time.monotonic()
    offset = None
    listed = False
    catalog_bytes = 0
    first_key_ms = None
    catalog_after_key = set()
    pick = None
    picked_at = None

    async def pick_source():
        nonlocal picked_at
        await asyncio.sleep(pick_delay)
        picked_at = time.monotonic()
        writer.write(message(6, DESKTOP))

    try:
        writer.write(message(23, HELLO if credit else LEGACY_HELLO))
        if report_rtt:
            writer.write(message(10, struct.pack(">d", time.monotonic())))
        while True:
            kind, key, wire_bytes, payload = await read_message(reader)
            if report_rtt and kind == 11:
                report_pong_rtt(writer, payload)
            if kind == 208:
                offset = 0
            elif offset is not None:
                offset += wire_bytes
            if offset is not None:
                writer.write(message(208, struct.pack(">Q", offset)))
            if kind == 2 and not listed:
                if idle_pick:
                    assert json.loads(payload)["active"] == {"none": {}}, "expected an idle window list"
                    if not legacy_batch:
                        pick = asyncio.create_task(pick_source())
                listed = True
            if first_key_ms is None:
                if kind in (3, 4, 5):
                    catalog_bytes += wire_bytes
                    if legacy_batch and pick is None:
                        pick = asyncio.create_task(pick_source())
                if kind == 1:
                    assert key and listed and (offset is not None) == credit, "unexpected first keyframe or credit state"
                    if legacy_batch:
                        assert 0 < catalog_bytes <= 64 * 1024, f"legacy batch placed {catalog_bytes} bytes ahead of video"
                    else:
                        assert catalog_bytes <= catalog_limit, (
                            f"{label}: {catalog_bytes} catalog bytes preceded the first keyframe (limit {catalog_limit})")
                    first_key_ms = (time.monotonic() - opened) * 1000
                    if pick_budget is not None:
                        pick_to_key = time.monotonic() - picked_at
                        assert pick_to_key <= pick_budget, (
                            f"{label}: pick-to-key took {pick_to_key * 1000:.1f} ms (budget {pick_budget * 1000:.0f} ms)")
                        print(f"{label}: pick to key {pick_to_key * 1000:.1f} ms, "
                              f"{catalog_bytes} catalog bytes before it")
                    if fast_catalog:
                        return
            elif kind in (3, 4, 5):
                catalog_after_key.add(kind)
                if len(catalog_after_key) == 3:
                    print(f"{label}: first keyframe at {first_key_ms:.1f} ms, "
                          f"{catalog_bytes} deferred bytes before it and all three kinds after it")
                    return
    finally:
        if pick is not None:
            pick.cancel()
        writer.close()
        await writer.wait_closed()


async def listening_port(process, pattern):
    while True:
        line = await asyncio.wait_for(process.stdout.readline(), 8)
        if not line:
            raise RuntimeError(f"fixture exited before opening a listener: {pattern!r}")
        match = re.search(pattern, line)
        if match:
            return int(match[1])


async def check_host(binary, *, catalog_fixture=None, confirmed_away=False, volume_catalog=False,
                     credit=True, pick_delay=0, profile=None, missing_picture=False, overflow=False, scaled_idle=False,
                     idle_bulk_fallback=False, legacy_batch=False, skip_timing=False):
    env = {**os.environ, "SILL_TEST_LOOPBACK": "1", "SILL_TEST_SOFTWARE_ENCODER": "1",
           "SILL_TEST_NO_ROUTER": "1", "SILL_TEST_NO_SCREEN": "1"}
    route = [] if confirmed_away else ["--home-paired"]
    door = b"Remote" if confirmed_away else b"Home"
    key_bytes = 140_000 if profile == "80ms/2M" else 50_000
    icon_bytes = 6000
    icons = (28 if credit else 10) if idle_bulk_fallback else 28 if legacy_batch else (
        91 if profile else 1 if catalog_fixture or volume_catalog else 0)
    host = await asyncio.create_subprocess_exec(
        str(binary.resolve()), "--synthetic", "--seconds", "20" if pick_delay >= 2 else "15", "--plain", *route,
        "--credit-check", "--kf", str(key_bytes), "--delta", "1000" if profile else "300000", "--fps", "12",
        "--icons", str(icons), "--icon-bytes", str(icon_bytes),
        "--thumbs", "9" if overflow else "1" if confirmed_away else "0",
        *(["--thumb-bytes", str(8 * 1024 * 1024)] if overflow else []),
        *(["--catalog-only"] if missing_picture or idle_bulk_fallback else []),
        *([catalog_fixture] if catalog_fixture else []), *(["--volume-catalog"] if volume_catalog else []),
        env=env, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
    relay = None
    try:
        port = await listening_port(host, door + rb" door listening on port (\d+).*loopback")
        if overflow:
            await deferred_catalog_limit(port)
            return
        if missing_picture:
            await asyncio.wait_for(catalog_session(port, confirmed_away=True, pick_without_picture=True, credit=credit), 4)
            return
        if idle_bulk_fallback:
            await asyncio.wait_for(catalog_session(port, confirmed_away=True, credit=credit, icons=icons,
                                                   pick_after_idle_release=True), 9)
            return
        if profile:
            rate, delay, jitter, loss = map(str, PROFILES[profile])
            relay = await asyncio.create_subprocess_exec(
                sys.executable, str(Path(__file__).with_name("bottleneck.py")),
                "--listen", "0", "--to", f"127.0.0.1:{port}", "--rate-mbps", rate,
                "--delay-ms", delay, "--jitter-ms", jitter, "--loss", loss, "--seed", "1",
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
            port = await listening_port(relay, rb"listening on 127\.0\.0\.1:(\d+)")
        if scaled_idle:
            # Credit on the shaped 5G-ok path finishes near 2 s. LAN, with a 350 ms grace,
            # finishes sooner. The wait is only a harness bound: a 4.5 s hold does not fit.
            return await asyncio.wait_for(
                catalog_session(port, confirmed_away=True, credit=credit, icons=91, report_rtt=not credit),
                2.3 if credit else 4.5)
        if catalog_fixture == "--idle-connect" or volume_catalog:
            idle_pick = catalog_fixture == "--idle-connect"
            label = f"{'credit' if credit else 'legacy'} away idle pick"
            if profile:
                label += f" at +{pick_delay:g} s on {profile}"
            if volume_catalog:
                startup = "idle pick" if idle_pick else "streaming at connect"
                label = f"confirmed away volume catalog ({startup})"
            if legacy_batch:
                label = "legacy pick after first idle batch"
            fast_catalog = profile == "5G-ok" and pick_delay > 0
            catalog_limit = 0
            if fast_catalog and credit:
                # A late fast pick may follow one complete catalog. Legacy viewers
                # in this check never report RTT and remain inside their default grace.
                catalog_limit = icons * (icon_bytes + HEADER.size) + 20_000 + 8_000 + 2 * HEADER.size
            pick_budget = None
            # Byte order is the gate for a pick inside the grace. A single shaped run's
            # pick-to-key time moves around, so the ramp rows do not add a time limit.
            if not skip_timing and (fast_catalog or profile == "80ms/2M"):
                mbps, rtt_ms, _, _ = PROFILES[profile]
                # The suite allows several RTTs for repair and scheduling, plus the
                # key's serialization time. The paired replays check the +50 ms gate.
                pick_budget = 8 * rtt_ms / 1000 + 8 * (key_bytes + HEADER.size) / (mbps * 1e6)
            await asyncio.wait_for(first_key_session(port, idle_pick=idle_pick, label=label,
                                                     credit=credit, pick_delay=pick_delay,
                                                     fast_catalog=fast_catalog, catalog_limit=catalog_limit,
                                                     pick_budget=pick_budget, legacy_batch=legacy_batch,
                                                     report_rtt=not credit and profile in RTT_PROFILES),
                                   12 if profile else 9 if legacy_batch else 2)
            return
        if catalog_fixture:
            await asyncio.wait_for(catalog_session(port, confirmed_away=confirmed_away), 2 if confirmed_away else 8)
            return
        old = await asyncio.wait_for(credit_session(port, keep_open=True), 5)
        try:
            await asyncio.wait_for(credit_session(port, move=True), 5)
        finally:
            old.close()
            await old.wait_closed()
        await asyncio.wait_for(credit_session(port, fallback=True), 6)
    finally:
        if relay is not None:
            if relay.returncode is None:
                relay.terminate()
            await relay.communicate()
        if host.returncode is None:
            host.terminate()
        await host.communicate()


async def check_catalog_fallback(binary):
    options = {"catalog_fixture": "--idle-connect", "confirmed_away": True}
    await check_host(binary, **options, missing_picture=True)
    await check_host(binary, **options, missing_picture=True, credit=False)
    await check_host(binary, **options, overflow=True)


async def check_scaled_idle_catalog(binary):
    options = {"catalog_fixture": "--idle-connect", "confirmed_away": True, "profile": "5G-ok", "scaled_idle": True}
    shaped = await check_host(binary, **options)
    await check_host(binary, **options, credit=False)
    # No pick on a LAN path. The catalog is the short grace, so it finishes before the
    # shaped idle run above. The comparison is the check; the print shows where it landed.
    lan_options = {**options, "profile": "lan"}
    lan = await check_host(binary, **lan_options)
    await check_host(binary, **lan_options, credit=False)
    assert lan < shaped, (
        f"LAN no-pick catalog finished at {lan:.3f} s, after the shaped idle catalog at {shaped:.3f} s")
    print(f"LAN no-pick catalog complete at {lan:.3f} s, before the shaped idle catalog at {shaped:.3f} s")


async def check_idle_bulk_fallback(binary):
    options = {"catalog_fixture": "--idle-connect", "confirmed_away": True, "idle_bulk_fallback": True}
    await asyncio.gather(check_host(binary, **options), check_host(binary, **options, credit=False))


async def check_picker_grace(binary):
    """Picks while the grace is open send no catalog ahead of the first key.

    The open grace is 1.5 s from just above LAN RTT through about 134 ms, then the
    ramp (about 2.2 s at 150 ms), and 4.5 s from 200 ms. A pick at +3 s on 150 ms
    is after that grace closes, so it is not a zero-byte row. Byte order is the
    assertion. The 80 ms rows at +1.0 and +1.2 s also keep their existing
    pick-to-key budget.
    """
    async def rows(profile, delays, skip_timing=False):
        options = {"catalog_fixture": "--idle-connect", "confirmed_away": True, "profile": profile,
                   "skip_timing": skip_timing}
        return await asyncio.gather(*(check_host(binary, **options, credit=credit, pick_delay=delay)
                                      for credit in (True, False) for delay in delays),
                                    return_exceptions=True)

    batches = [
        await rows("80ms/2M", (1, 1.2)),
        await rows("80ms/2M", (1.4,), skip_timing=True),
        await rows("150ms/2M", (1, 2), skip_timing=True),
        await rows("200ms/2M", (1, 2, 3), skip_timing=True),
    ]
    failures = [str(result) for batch in batches for result in batch if isinstance(result, BaseException)]
    assert not failures, "\n".join(failures)


async def main(binary):
    await check_host(binary)
    await check_host(binary, catalog_fixture="--catalog-only")
    await check_host(binary, catalog_fixture="--stopped-catalog")
    await check_host(binary, catalog_fixture="--stopped-catalog", confirmed_away=True)
    await check_host(binary, catalog_fixture="--idle-connect", confirmed_away=True)
    await check_host(binary, catalog_fixture="--idle-connect", confirmed_away=True, volume_catalog=True)
    await check_host(binary, confirmed_away=True, volume_catalog=True)
    await check_host(binary, catalog_fixture="--idle-connect", confirmed_away=True, credit=False)
    late = [check_host(binary, catalog_fixture="--idle-connect", confirmed_away=True,
                       credit=credit, pick_delay=delay, profile=profile)
            for profile in ("5G-ok", "bad") for credit in (True, False) for delay in (2, 3)]
    results = await asyncio.gather(*late, return_exceptions=True)
    for result in results:
        if isinstance(result, BaseException):
            raise result
    await check_catalog_fallback(binary)
    await check_scaled_idle_catalog(binary)
    await check_idle_bulk_fallback(binary)
    await check_host(binary, catalog_fixture="--idle-connect", confirmed_away=True, credit=False, legacy_batch=True)
    await check_picker_grace(binary)
    print("credit-check passed, including the 1.5 s grace floor, the 130–200 ms ramp and LAN no-pick delivery")


if __name__ == "__main__":
    binary = Path(sys.argv[1])
    entry = next((check for flag, check in (("--catalog-fallback-only", check_catalog_fallback),
                  ("--scaled-idle-only", check_scaled_idle_catalog),
                  ("--bulk-fallback-only", check_idle_bulk_fallback),
                  ("--picker-grace-only", check_picker_grace)) if flag in sys.argv), main)
    asyncio.run(entry(binary))
