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
HELLO = json.dumps({"protocol": 1, "device": "credit fixture", "viewerCredit": 1}).encode()


def message(kind, payload=b""):
    return HEADER.pack(kind, time.time(), 0, len(payload)) + payload


async def read_message(reader):
    header = await reader.readexactly(HEADER.size)
    kind, _, key, size = HEADER.unpack(header)
    await reader.readexactly(size)
    return kind, bool(key), HEADER.size + size


async def credit_session(port, *, move=False, fallback=False, keep_open=False):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    opened = time.monotonic()
    deltas = 0
    try:
        writer.write(message(23, HELLO))
        offset = None
        probing = move
        while True:
            kind, key, wire_bytes = await read_message(reader)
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


async def catalog_session(port):
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    try:
        writer.write(message(23, HELLO))
        kinds = set()
        while not {4, 5}.issubset(kinds):
            kind, _, _ = await read_message(reader)
            assert kind != 1, "the catalog fixture unexpectedly started video"
            kinds.add(kind)
        assert 208 in kinds, "catalog arrived without negotiating credit"
    finally:
        writer.close()
        await writer.wait_closed()


async def check_host(binary, *, catalog_fixture=None):
    env = {**os.environ, "SILL_TEST_LOOPBACK": "1", "SILL_TEST_SOFTWARE_ENCODER": "1",
           "SILL_TEST_NO_ROUTER": "1", "SILL_TEST_NO_SCREEN": "1"}
    host = await asyncio.create_subprocess_exec(
        str(binary.resolve()), "--synthetic", "--seconds", "15", "--home-paired", "--plain",
        "--credit-check", "--kf", "50000", "--delta", "300000", "--fps", "12",
        "--icons", "1" if catalog_fixture else "0", "--thumbs", "0",
        *([catalog_fixture] if catalog_fixture else []),
        env=env, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
    try:
        while True:
            line = await asyncio.wait_for(host.stdout.readline(), 8)
            if not line:
                raise RuntimeError("synthetic host exited before opening the Home door")
            match = re.search(rb"Home door listening on port (\d+).*loopback", line)
            if match:
                port = int(match[1])
                break
        if catalog_fixture:
            await asyncio.wait_for(catalog_session(port), 8)
            return
        old = await asyncio.wait_for(credit_session(port, keep_open=True), 5)
        try:
            await asyncio.wait_for(credit_session(port, move=True), 5)
        finally:
            old.close()
            await old.wait_closed()
        await asyncio.wait_for(credit_session(port, fallback=True), 6)
    finally:
        if host.returncode is None:
            host.terminate()
        await host.communicate()


async def main(binary):
    await check_host(binary)
    await check_host(binary, catalog_fixture="--catalog-only")
    await check_host(binary, catalog_fixture="--stopped-catalog")
    print("4 passed: paired Home move keeps credit live, unconfirmed credit falls back, idle and stopped catalogs release")


if __name__ == "__main__":
    asyncio.run(main(Path(sys.argv[1])))
