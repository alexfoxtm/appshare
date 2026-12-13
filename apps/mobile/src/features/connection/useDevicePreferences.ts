import * as SecureStore from "expo-secure-store";
import { useEffect, useSyncExternalStore } from "react";
import { AppState } from "react-native";

import type { Row } from "../../connection/homePairing";

/** The fields that identify one saved-Mac pairing revision. */
export type FavoriteRow = Pick<Row, "macId" | "source">;

export type DeviceLayout = "grid" | "list";

interface DevicePreferencesState {
  readonly layout: DeviceLayout;
  readonly favorites: ReadonlySet<string>;
}

const LAYOUT_KEY = "appshare.devices.layout";
const FAVORITES_KEY = "appshare.devices.favorites";
// SecureStore keeps values near 2 KB, and reconcile keeps this to the saved-Mac cap.
const MAX_FAVORITES = 48;
const HASH_VERSION = "device-favorite-v1";
function hashFavorite(seed: string): string {
  let h1 = 1779033703;
  let h2 = 3144134277;
  let h3 = 1013904242;
  let h4 = 2773480762;
  for (let index = 0; index < seed.length; index++) {
    const code = seed.charCodeAt(index);
    h1 = h2 ^ Math.imul(h1 ^ code, 597399067);
    h2 = h3 ^ Math.imul(h2 ^ code, 2869860233);
    h3 = h4 ^ Math.imul(h3 ^ code, 951274213);
    h4 = h1 ^ Math.imul(h4 ^ code, 2716044179);
  }
  h1 = Math.imul(h3 ^ (h1 >>> 18), 597399067);
  h2 = Math.imul(h4 ^ (h2 >>> 22), 2869860233);
  h3 = Math.imul(h1 ^ (h3 >>> 17), 951274213);
  h4 = Math.imul(h2 ^ (h4 >>> 19), 2716044179);
  h1 ^= h2 ^ h3 ^ h4;
  h2 ^= h1;
  h3 ^= h1;
  h4 ^= h1;
  return [h1, h2, h3, h4]
    .map((value) => (value >>> 0).toString(16).padStart(8, "0"))
    .join("");
}

// A native revision changes when the process restarts. A favorite is a display
// preference only. Viewing and Forget still require the current row and revision.
export function deviceFavoriteKey(row: FavoriteRow): string {
  return hashFavorite(`${HASH_VERSION}\u0000${row.source}\u0000${row.macId}`);
}

function sameFavorites(left: ReadonlySet<string>, right: ReadonlySet<string>): boolean {
  if (left === right) return true;
  if (left.size !== right.size) return false;
  for (const value of left) if (!right.has(value)) return false;
  return true;
}

function filterFavorites(
  favorites: ReadonlySet<string>,
  allowed: ReadonlySet<string>,
): ReadonlySet<string> {
  let changed = false;
  const filtered = new Set<string>();
  for (const value of favorites) {
    if (allowed.has(value)) filtered.add(value);
    else changed = true;
  }
  if (!changed) return favorites;
  return filtered;
}

function parseLayout(raw: string | null): DeviceLayout {
  return raw === "list" ? "list" : "grid";
}

function parseFavorites(raw: string | null): ReadonlySet<string> {
  if (!raw) return new Set();
  const favorites = new Set<string>();
  for (const value of raw.split(",")) {
    if (favorites.size >= MAX_FAVORITES) break;
    if (/^[0-9a-f]{32}$/.test(value)) favorites.add(value);
  }
  return favorites;
}

function serializeFavorites(favorites: ReadonlySet<string>): string {
  return [...favorites].join(",");
}


// Only the local presentation preference is shared across route remounts. A
// favorite never supplies a pairing revision, route token or authorization.
let current: DevicePreferencesState = { layout: "grid", favorites: new Set() };
const subscribers = new Set<() => void>();
const snapshot = () => current;
function subscribe(listener: () => void) {
  subscribers.add(listener);
  return () => { subscribers.delete(listener); };
}
function publish(next: DevicePreferencesState) {
  if (next.layout === current.layout && sameFavorites(next.favorites, current.favorites)) return;
  current = next;
  for (const listener of subscribers) listener();
}

let layoutChanged = false;
let storedLayout: DeviceLayout | undefined;
let storedFavorites: string | undefined;
let currentRows: ReadonlySet<string> | undefined;
let retained: ReadonlySet<string> | undefined;
const edits = new Map<string, boolean>();
let writing = false;
let requested = false;

async function syncLayout() {
  if (storedLayout === undefined) {
    storedLayout = parseLayout(await SecureStore.getItemAsync(LAYOUT_KEY));
    if (!layoutChanged) publish({ ...current, layout: storedLayout });
  }
  const value = current.layout;
  if (value === storedLayout) return;
  await SecureStore.setItemAsync(LAYOUT_KEY, value);
  storedLayout = value;
}

async function syncFavorites() {
  if (storedFavorites === undefined) {
    const stored = parseFavorites(await SecureStore.getItemAsync(FAVORITES_KEY));
    const next = new Set(retained ? filterFavorites(stored, retained) : stored);
    for (const [key, selected] of edits) {
      if (selected) next.add(key);
      else next.delete(key);
    }
    edits.clear();
    retained = undefined;
    storedFavorites = serializeFavorites(stored);
    publish({ ...current, favorites: next });
  }
  const value = serializeFavorites(current.favorites);
  if (value === storedFavorites) return;
  if (value) await SecureStore.setItemAsync(FAVORITES_KEY, value);
  else await SecureStore.deleteItemAsync(FAVORITES_KEY);
  storedFavorites = value;
}

async function synchronize() {
  requested = true;
  if (writing) return;
  writing = true;
  try {
    // A failed read cannot overwrite an unseen value. A failed write stays
    // dirty until the next foreground, snapshot, or interaction.
    while (requested) {
      requested = false;
      await Promise.allSettled([syncLayout(), syncFavorites()]);
    }
  } finally {
    writing = false;
  }
}

function toggleLayout() {
  layoutChanged = true;
  publish({ ...current, layout: current.layout === "grid" ? "list" : "grid" });
  void synchronize();
}

function toggleFavorite(row: Row) {
  const key = deviceFavoriteKey(row);
  if (row.state !== "saved" || !currentRows?.has(key)) return;
  const next = new Set(current.favorites);
  if (next.has(key)) next.delete(key);
  else if (next.size < MAX_FAVORITES) next.add(key);
  if (storedFavorites === undefined) edits.set(key, next.has(key));
  publish({ ...current, favorites: next });
  void synchronize();
}

function reconcileFavorites(rows: readonly Row[]) {
  const allowed = new Set(rows.filter(row => row.state === "saved").map(deviceFavoriteKey));
  currentRows = allowed;
  if (storedFavorites === undefined) {
    // Remember every disappearance while storage is unavailable. A later
    // pairing of the same Mac must not revive the old star by itself.
    retained = retained ? filterFavorites(retained, allowed) : allowed;
    for (const key of edits.keys()) {
      if (!allowed.has(key)) edits.delete(key);
    }
  }
  publish({ ...current, favorites: filterFavorites(current.favorites, allowed) });
  void synchronize();
}

export function useDevicePreferences() {
  const state = useSyncExternalStore(subscribe, snapshot, snapshot);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- refresh private preferences when the protected store becomes available
  useEffect(() => {
    void synchronize();
    const subscription = AppState.addEventListener("change", (phase) => {
      if (phase === "active") void synchronize();
    });
    return () => subscription.remove();
  }, []);
  return { ...state, toggleLayout, toggleFavorite, reconcileFavorites };
}
