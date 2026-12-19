import type { EnvironmentId, ThreadId } from "@t3tools/contracts";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

import type * as TerminalUiStateModule from "./terminalUiState";

let cacheTerminalGridSize: typeof TerminalUiStateModule.cacheTerminalGridSize;
let getCachedTerminalGridSize: typeof TerminalUiStateModule.getCachedTerminalGridSize;
let MAX_TERMINAL_GRID_SIZES: typeof TerminalUiStateModule.MAX_TERMINAL_GRID_SIZES;

beforeEach(async () => {
  vi.resetModules();
  const module = await import("./terminalUiState");
  cacheTerminalGridSize = module.cacheTerminalGridSize;
  getCachedTerminalGridSize = module.getCachedTerminalGridSize;
  MAX_TERMINAL_GRID_SIZES = module.MAX_TERMINAL_GRID_SIZES;
});

function target(index: number): TerminalUiStateModule.TerminalUiStateTarget {
  return {
    environmentId: `env-497-${index}` as EnvironmentId,
    threadId: `thread-497-${index}` as ThreadId,
    terminalId: `terminal-497-${index}`,
  };
}

describe("terminalUiState grid-size cache", () => {
  it("normalizes every dimension to an integer of at least 1", () => {
    const cases: Array<{ input: number; expected: number }> = [
      { input: Number.NaN, expected: 1 },
      { input: Number.POSITIVE_INFINITY, expected: 1 },
      { input: Number.NEGATIVE_INFINITY, expected: 1 },
      { input: 0, expected: 1 },
      { input: -5, expected: 1 },
      { input: 0.5, expected: 1 },
      { input: 12.9, expected: 12 },
      { input: 80, expected: 80 },
    ];

    for (const [index, entry] of cases.entries()) {
      const key = target(index);
      const stored = cacheTerminalGridSize(key, { cols: entry.input, rows: 24 });
      expect(stored).toEqual({ cols: entry.expected, rows: 24 });
      expect(getCachedTerminalGridSize(key)).toEqual({ cols: entry.expected, rows: 24 });
    }
  });

  it("overwrites an existing target instead of keeping a duplicate", () => {
    const key = target(0);
    cacheTerminalGridSize(key, { cols: 80, rows: 24 });
    cacheTerminalGridSize(key, { cols: 120, rows: 40 });

    expect(getCachedTerminalGridSize(key)).toEqual({ cols: 120, rows: 40 });
    expect(getCachedTerminalGridSize(target(999))).toBeNull();
  });

  it("evicts the oldest target once the cache passes the cap", () => {
    for (let index = 0; index < MAX_TERMINAL_GRID_SIZES + 2; index += 1) {
      cacheTerminalGridSize(target(index), { cols: 80 + index, rows: 24 });
    }

    expect(getCachedTerminalGridSize(target(0))).toBeNull();
    expect(getCachedTerminalGridSize(target(1))).toBeNull();
    expect(getCachedTerminalGridSize(target(2))).toEqual({ cols: 82, rows: 24 });
    expect(getCachedTerminalGridSize(target(MAX_TERMINAL_GRID_SIZES + 1))).toEqual({
      cols: 80 + MAX_TERMINAL_GRID_SIZES + 1,
      rows: 24,
    });
  });

  it("keeps a terminal that resizes recently after the cache fills up", () => {
    const resized = target(0);
    cacheTerminalGridSize(resized, { cols: 100, rows: 30 });
    for (let index = 1; index < MAX_TERMINAL_GRID_SIZES; index += 1) {
      cacheTerminalGridSize(target(index), { cols: 80, rows: 24 });
    }
    // Refresh the original terminal: it must survive the next eviction.
    cacheTerminalGridSize(resized, { cols: 111, rows: 33 });
    cacheTerminalGridSize(target(MAX_TERMINAL_GRID_SIZES), { cols: 80, rows: 24 });

    expect(getCachedTerminalGridSize(resized)).toEqual({ cols: 111, rows: 33 });
    expect(getCachedTerminalGridSize(target(1))).toBeNull();
    expect(getCachedTerminalGridSize(target(2))).toEqual({ cols: 80, rows: 24 });
  });
});
