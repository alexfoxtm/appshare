#!/usr/bin/env python3
"""Add queue peak telemetry to the harness's copy of StreamServer.swift on each side."""
import sys

source = sys.stdin.read()
pending = "        var pendingBytes = 0\n"
sweep = "        lastSweepAt = now\n"
unregister = "        guard let client = clients.removeValue(forKey: id) else { return }\n"
if not all(source.count(anchor) == 1 for anchor in (pending, sweep, unregister)):
    # Historical sources are still usable by the original cases.
    print("instrument.py: this revision has no supported queue instrumentation", file=sys.stderr)
else:
    source = source.replace(pending, """        var pacingHarnessPeak = 0
        var pendingBytes = 0 {
            didSet { pacingHarnessPeak = max(pacingHarnessPeak, pendingBytes) }
        }
""")
    source = source.replace(sweep, sweep + """        for client in clients.values {
            print("HXQ peak \\(client.pacingHarnessPeak)")
            client.pacingHarnessPeak = client.pendingBytes
        }
""")
    source = source.replace(unregister, unregister + '        print("HXQ peak \\(client.pacingHarnessPeak)")\n')
sys.stdout.write(source)
