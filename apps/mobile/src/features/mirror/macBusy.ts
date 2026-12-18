/**
 * Macs that refused this device because another device already holds them.
 * The Mirror route is the only place that can see the Mac's busy goodbye, and
 * Home draws the saved-Mac card, so the fact lives here for this app run:
 * nothing is persisted and a successful connection clears it.
 */

import { useSyncExternalStore } from "react";

let busy: ReadonlySet<string> = new Set();
const listeners = new Set<() => void>();

function publish(next: ReadonlySet<string>) {
  if (next === busy) return;
  busy = next;
  for (const listener of listeners) listener();
}

/** The Mac refused with its busy reason: another device is connected. */
export function markMacBusy(macId: string): void {
  if (!macId || busy.has(macId)) return;
  const next = new Set(busy);
  next.add(macId);
  publish(next);
}

/** The busy claim no longer holds: this device connected, or the Mac said otherwise. */
export function clearMacBusy(macId: string): void {
  if (!busy.has(macId)) return;
  const next = new Set(busy);
  next.delete(macId);
  publish(next);
}

export function isMacBusy(macId: string): boolean {
  return busy.has(macId);
}

export function subscribeMacBusy(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** Re-renders the caller when this Mac's busy claim changes. */
export function useMacBusy(macId: string): boolean {
  return useSyncExternalStore(
    subscribeMacBusy,
    () => busy.has(macId),
    () => busy.has(macId),
  );
}
