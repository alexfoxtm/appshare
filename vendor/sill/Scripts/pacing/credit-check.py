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


def message(kind, payload=b""):
    return HEADER.pack(kind, time.time(), 0, len(payload)) + payload


async def read_message(reader):
    header = await reader.readexactly(HEADER.size)
    kind, _, key, size = HEADER.unpack(header)
    payload = await reader.readexactly(size)
    return kind, bool(key), HEADER.size + size, payload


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


async def catalog_session(port, *, confirmed_away=False):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    opened = time.monotonic()
    try:
        writer.write(message(23, HELLO))
        kinds = set()
        expected = {3, 4, 5} if confirmed_away else {4, 5}
        offset = None
        while not expected.issubset(kinds):
            kind, _, wire_bytes, _ = await read_message(reader)
            assert kind != 1, "the catalog fixture unexpectedly started video"
            if kind == 208:
                offset = 0
            elif offset is not None:
                offset += wire_bytes
            if confirmed_away:
                if kind in expected:
                    assert offset is not None, "away catalog bypassed negotiated credit"
                if offset is not None:
                    writer.write(message(208, struct.pack(">Q", offset)))
                    await writer.drain()
            kinds.add(kind)
        assert 208 in kinds, "catalog arrived without negotiating credit"
        if confirmed_away:
            print(f"confirmed away stopped catalog: all three kinds at {(time.monotonic() - opened) * 1000:.1f} ms")
    finally:
        writer.close()
        await writer.wait_closed()


async def first_key_session(port, *, idle_pick, label, credit=True, pick_delay=0):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    opened = time.monotonic()
    offset = None
    listed = False
    catalog_bytes = 0
    first_key_ms = None
    catalog_after_key = set()
    pick = None

    async def pick_source():
        await asyncio.sleep(pick_delay)
        writer.write(message(6, DESKTOP))

    try:
        writer.write(message(23, HELLO if credit else LEGACY_HELLO))
        while True:
            kind, key, wire_bytes, payload = await read_message(reader)
            if kind == 208:
                offset = 0
            elif offset is not None:
                offset += wire_bytes
            if offset is not None:
                writer.write(message(208, struct.pack(">Q", offset)))
            if kind == 2 and not listed:
                if idle_pick:
                    assert json.loads(payload)["active"] == {"none": {}}, "expected an idle window list"
                    pick = asyncio.create_task(pick_source())
                listed = True
            if first_key_ms is None:
                if kind in (3, 4, 5):
                    catalog_bytes += wire_bytes
                if kind == 1:
                    assert key and listed and (offset is not None) == credit, "unexpected first keyframe or credit state"
                    limit = 64 * 1024 if pick_delay and not credit else 0
                    assert catalog_bytes <= limit, f"{catalog_bytes} deferred catalog bytes preceded the first keyframe (limit {limit})"
                    first_key_ms = (time.monotonic() - opened) * 1000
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
                     credit=True, pick_delay=0, profile=None):
    env = {**os.environ, "SILL_TEST_LOOPBACK": "1", "SILL_TEST_SOFTWARE_ENCODER": "1",
           "SILL_TEST_NO_ROUTER": "1", "SILL_TEST_NO_SCREEN": "1"}
    route = [] if confirmed_away else ["--home-paired"]
    door = b"Remote" if confirmed_away else b"Home"
    host = await asyncio.create_subprocess_exec(
        str(binary.resolve()), "--synthetic", "--seconds", "15", "--plain", *route,
        "--credit-check", "--kf", "50000", "--delta", "1000" if profile else "300000", "--fps", "12",
        "--icons", "91" if profile else "1" if catalog_fixture or volume_catalog else "0",
        "--thumbs", "1" if confirmed_away else "0",
        *([catalog_fixture] if catalog_fixture else []), *(["--volume-catalog"] if volume_catalog else []),
        env=env, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
    relay = None
    try:
        port = await listening_port(host, door + rb" door listening on port (\d+).*loopback")
        if profile:
            rate, delay, jitter, loss = {"5G-ok": ("20", "80", "20", ".01"), "bad": ("2", "300", "100", ".05")}[profile]
            relay = await asyncio.create_subprocess_exec(
                sys.executable, str(Path(__file__).with_name("bottleneck.py")),
                "--listen", "0", "--to", f"127.0.0.1:{port}", "--rate-mbps", rate,
                "--delay-ms", delay, "--jitter-ms", jitter, "--loss", loss, "--seed", "1",
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
            port = await listening_port(relay, rb"listening on 127\.0\.0\.1:(\d+)")
        if catalog_fixture == "--idle-connect" or volume_catalog:
            idle_pick = catalog_fixture == "--idle-connect"
            label = f"{'credit' if credit else 'legacy'} away idle pick"
            if profile:
                label += f" at +{pick_delay:g} s on {profile}"
            if volume_catalog:
                startup = "idle pick" if idle_pick else "streaming at connect"
                label = f"confirmed away volume catalog ({startup})"
            await asyncio.wait_for(first_key_session(port, idle_pick=idle_pick, label=label,
                                                     credit=credit, pick_delay=pick_delay), 12 if profile else 2)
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
    print("17 passed, including eight late picks and the legacy idle pick")


if __name__ == "__main__":
    asyncio.run(main(Path(sys.argv[1])))
