import type { EnvironmentId, ThreadId } from "@t3tools/contracts";

export interface TerminalGridSize {
  readonly cols: number;
  readonly rows: number;
}

export interface TerminalUiStateTarget {
  readonly environmentId: EnvironmentId;
  readonly threadId: ThreadId;
  readonly terminalId: string;
}

export const MAX_TERMINAL_GRID_SIZES = 32;

const terminalGridSizeCache = new Map<string, TerminalGridSize>();

function terminalUiStateKey(target: TerminalUiStateTarget): string {
  return `${target.environmentId}:${target.threadId}:${target.terminalId}`;
}

function clampGridDimension(value: number): number {
  if (!Number.isFinite(value)) {
    return 1;
  }
  return Math.max(1, Math.floor(value));
}

export function getCachedTerminalGridSize(target: TerminalUiStateTarget): TerminalGridSize | null {
  return terminalGridSizeCache.get(terminalUiStateKey(target)) ?? null;
}

export function cacheTerminalGridSize(
  target: TerminalUiStateTarget,
  size: TerminalGridSize,
): TerminalGridSize {
  const normalized = {
    cols: clampGridDimension(size.cols),
    rows: clampGridDimension(size.rows),
  };
  const key = terminalUiStateKey(target);
  // Re-insert so the most recently resized terminal lives longest in the bounded cache.
  terminalGridSizeCache.delete(key);
  terminalGridSizeCache.set(key, normalized);
  while (terminalGridSizeCache.size > MAX_TERMINAL_GRID_SIZES) {
    const oldest = terminalGridSizeCache.keys().next();
    if (oldest.done) {
      break;
    }
    terminalGridSizeCache.delete(oldest.value);
  }
  return normalized;
}
