/**
 * The Devices layout and favorites are a local presentation preference behind a
 * module-level store. These rows pin what is read back, what is written, and
 * what survives a Mac disappearing while storage is unreadable.
 */

import { expect, it, vi } from "vite-plus/test";

import type { Row } from "../../connection/homePairing";
import { deviceFavoriteKey } from "./savedMacs";

const LAYOUT_KEY = "appshare.devices.layout";
const FAVORITES_KEY = "appshare.devices.favorites";
const MAX_FAVORITES = 48;

type Preferences = ReturnType<(typeof import("./useDevicePreferences"))["useDevicePreferences"]>;
type StoreState = Pick<Preferences, "layout" | "favorites">;

interface Mount {
  effectsRan: boolean;
  cleanups: Array<() => void>;
  unsubscribe: (() => void) | undefined;
  getSnapshot: (() => StoreState) | undefined;
  state: Preferences;
  notifications: number;
}

const harness = vi.hoisted(() => ({
  values: new Map<string, string>(),
  reads: 0,
  setCalls: [] as Array<[string, string]>,
  deleteCalls: [] as string[],
  failReads: false,
  failWrites: false,
  writeGate: null as Promise<void> | null,
  appStateEvents: [] as string[],
  appStateListeners: new Set<(phase: string) => void>(),
  mount: null as Mount | null,
}));

vi.mock("expo-secure-store", () => ({
  getItemAsync: async (key: string) => {
    harness.reads += 1;
    if (harness.failReads) throw new Error("read failed");
    return harness.values.get(key) ?? null;
  },
  setItemAsync: async (key: string, value: string) => {
    harness.setCalls.push([key, value]);
    if (harness.writeGate) await harness.writeGate;
    if (harness.failWrites) throw new Error("write failed");
    harness.values.set(key, value);
  },
  deleteItemAsync: async (key: string) => {
    harness.deleteCalls.push(key);
    harness.values.delete(key);
  },
}));

vi.mock("react-native", () => ({
  AppState: {
    addEventListener: (event: string, listener: (phase: string) => void) => {
      harness.appStateEvents.push(event);
      harness.appStateListeners.add(listener);
      return { remove: () => harness.appStateListeners.delete(listener) };
    },
  },
}));

// The hook only uses these two React APIs, so a small harness stands in for a
// renderer: it subscribes once per mount and runs the effect once.
vi.mock("react", () => ({
  useEffect: (effect: () => void | (() => void)) => {
    const mount = harness.mount;
    if (!mount || mount.effectsRan) return;
    mount.effectsRan = true;
    const cleanup = effect();
    if (typeof cleanup === "function") mount.cleanups.push(cleanup);
  },
  useSyncExternalStore: (
    subscribe: (listener: () => void) => () => void,
    getSnapshot: () => StoreState,
  ) => {
    const mount = harness.mount;
    if (!mount) throw new Error("useDevicePreferences mounted without a harness");
    if (!mount.unsubscribe) {
      mount.getSnapshot = getSnapshot;
      mount.unsubscribe = subscribe(() => {
        mount.notifications += 1;
        mount.state = { ...mount.state, ...getSnapshot() };
      });
    }
    return getSnapshot();
  },
}));

async function flush(turns = 50) {
  for (let turn = 0; turn < turns; turn++) await Promise.resolve();
}

function mountHook(hook: () => Preferences): Mount {
  const mount: Mount = {
    effectsRan: false,
    cleanups: [],
    unsubscribe: undefined,
    getSnapshot: undefined,
    state: undefined as never,
    notifications: 0,
  };
  harness.mount = mount;
  mount.state = hook();
  return mount;
}

interface SetupOptions {
  layout?: string | null;
  favorites?: string | null;
  failReads?: boolean;
  failWrites?: boolean;
}

async function setup(options: SetupOptions = {}): Promise<Mount> {
  harness.values.clear();
  harness.reads = 0;
  harness.setCalls.length = 0;
  harness.deleteCalls.length = 0;
  harness.failReads = options.failReads ?? false;
  harness.failWrites = options.failWrites ?? false;
  harness.writeGate = null;
  harness.appStateEvents.length = 0;
  harness.appStateListeners.clear();
  harness.mount = null;
  if (options.layout != null) harness.values.set(LAYOUT_KEY, options.layout);
  if (options.favorites != null) harness.values.set(FAVORITES_KEY, options.favorites);
  vi.resetModules();
  const { useDevicePreferences } = await import("./useDevicePreferences");
  const mount = mountHook(useDevicePreferences);
  await flush();
  return mount;
}

function activate() {
  for (const listener of harness.appStateListeners) listener("active");
}

function savedRow(macId: string, source: Row["source"] = "wifi"): Row {
  return { macId, name: macId, source, state: "saved", revision: "r1" };
}

function retiredRow(macId: string, source: Row["source"] = "wifi"): Row {
  return { macId, name: macId, source, state: "re-pair-required", revision: "r1" };
}

const hexId = (value: number) => value.toString(16).padStart(32, "0");

it.each([
  ["list", "list"],
  ["grid", "grid"],
  [null, "grid"],
  ["", "grid"],
  ["LIST", "grid"],
] as const)("parses the stored layout %s as %s", async (raw, expected) => {
  const mount = await setup({ layout: raw });
  expect(mount.state.layout).toBe(expected);
});

it.each([
  ["no stored value", null, []],
  ["an empty value", "", []],
  ["valid ids", `${hexId(1)},${hexId(2)}`, [hexId(1), hexId(2)]],
  ["a wrong length", `${hexId(1)},${"a".repeat(31)}`, [hexId(1)]],
  ["uppercase", `${hexId(1)},${"A".repeat(32)}`, [hexId(1)]],
  ["non-hex", `${hexId(1)},${"g".repeat(32)}`, [hexId(1)]],
  ["empty segments", `,${hexId(1)},,${hexId(2)},`, [hexId(1), hexId(2)]],
] as const)("keeps %s from stored favorites", async (_label, raw, expected) => {
  const mount = await setup({ favorites: raw });
  expect([...mount.state.favorites]).toEqual(expected);
});

it("keeps only the first 48 stored favorites", async () => {
  const ids = Array.from({ length: MAX_FAVORITES + 1 }, (_, index) => hexId(index));
  const mount = await setup({ favorites: ids.join(",") });
  expect([...mount.state.favorites]).toEqual(ids.slice(0, MAX_FAVORITES));
  expect(mount.state.favorites.has(ids[MAX_FAVORITES]!)).toBe(false);
});

it("deletes the favorite entry when the set becomes empty", async () => {
  const row = savedRow("A");
  const mount = await setup({ favorites: deviceFavoriteKey(row) });
  mount.state.reconcileFavorites([]);
  await flush();
  expect(harness.deleteCalls).toContain(FAVORITES_KEY);
  expect(harness.setCalls.filter(([key]) => key === FAVORITES_KEY)).toEqual([]);
});

it("writes a non-empty favorite set as a comma-joined value", async () => {
  const first = savedRow("A");
  const second = savedRow("B");
  const mount = await setup({ favorites: deviceFavoriteKey(first) });
  mount.state.reconcileFavorites([first, second]);
  mount.state.toggleFavorite(second);
  await flush();
  expect(harness.setCalls).toContainEqual([
    FAVORITES_KEY,
    `${deviceFavoriteKey(first)},${deviceFavoriteKey(second)}`,
  ]);
});

it("writes a changed layout", async () => {
  const mount = await setup();
  mount.state.toggleLayout();
  await flush();
  expect(harness.setCalls).toContainEqual([LAYOUT_KEY, "list"]);
});

it("ignores a favorite toggle for a row that is not saved", async () => {
  const row = retiredRow("A");
  const mount = await setup();
  mount.state.reconcileFavorites([row]);
  mount.state.toggleFavorite(row);
  await flush();
  expect(mount.state.favorites.size).toBe(0);
  expect(harness.setCalls).toEqual([]);
});

it("ignores a saved row that is not in the current rows", async () => {
  const listed = savedRow("A");
  const other = savedRow("B");
  const mount = await setup();
  mount.state.reconcileFavorites([listed]);
  mount.state.toggleFavorite(other);
  await flush();
  expect(mount.state.favorites.size).toBe(0);
  expect(harness.setCalls).toEqual([]);
});

it("adds a saved row's favorite", async () => {
  const row = savedRow("A");
  const mount = await setup();
  mount.state.reconcileFavorites([row]);
  mount.state.toggleFavorite(row);
  await flush();
  expect(mount.state.favorites).toEqual(new Set([deviceFavoriteKey(row)]));
});

it("removes an existing favorite", async () => {
  const row = savedRow("A");
  const mount = await setup({ favorites: deviceFavoriteKey(row) });
  mount.state.reconcileFavorites([row]);
  mount.state.toggleFavorite(row);
  await flush();
  expect(mount.state.favorites.size).toBe(0);
});

it("refuses the 49th favorite", async () => {
  const rows = Array.from({ length: MAX_FAVORITES + 1 }, (_, index) => savedRow(`M${index}`));
  const mount = await setup();
  mount.state.reconcileFavorites(rows);
  for (const row of rows) {
    mount.state.toggleFavorite(row);
    await flush();
  }
  expect(mount.state.favorites.size).toBe(MAX_FAVORITES);
  expect(mount.state.favorites.has(deviceFavoriteKey(rows[MAX_FAVORITES]!))).toBe(false);
});

it("drops a favorite whose row is no longer saved", async () => {
  const kept = savedRow("A");
  const retired = retiredRow("B");
  const mount = await setup({
    favorites: `${deviceFavoriteKey(kept)},${deviceFavoriteKey(retired)}`,
  });
  mount.state.reconcileFavorites([kept, retired]);
  await flush();
  expect([...mount.state.favorites]).toEqual([deviceFavoriteKey(kept)]);
});

it("does not revive a removed Mac's star after re-pairing while storage was unreadable", async () => {
  const row = savedRow("A");
  const key = deviceFavoriteKey(row);
  const mount = await setup({ favorites: key, failReads: true });
  expect(mount.state.favorites.size).toBe(0);
  mount.state.reconcileFavorites([row]);
  mount.state.reconcileFavorites([]);
  mount.state.reconcileFavorites([row]);
  harness.failReads = false;
  activate();
  await flush();
  expect(mount.state.favorites.has(key)).toBe(false);
  expect(harness.deleteCalls).toContain(FAVORITES_KEY);
});

it("flips the layout and notifies subscribers, and stays quiet when nothing changes", async () => {
  const row = savedRow("A");
  const mount = await setup({ layout: "grid" });
  expect(mount.notifications).toBe(0);
  mount.state.toggleLayout();
  expect(mount.state.layout).toBe("list");
  expect(mount.notifications).toBe(1);
  mount.state.toggleLayout();
  expect(mount.state.layout).toBe("grid");
  expect(mount.notifications).toBe(2);
  mount.state.reconcileFavorites([row]);
  mount.state.toggleFavorite(row);
  const afterAdd = mount.notifications;
  expect(afterAdd).toBe(3);
  mount.state.reconcileFavorites([row]);
  await flush();
  expect(mount.notifications).toBe(afterAdd);
});

it("keeps the current value after a failed read and retries on foreground", async () => {
  const mount = await setup({ layout: "list", failReads: true });
  expect(mount.state.layout).toBe("grid");
  harness.failReads = false;
  activate();
  await flush();
  expect(mount.state.layout).toBe("list");
});

it("retries a failed read on the next interaction", async () => {
  const row = savedRow("A");
  const mount = await setup({
    layout: "list",
    favorites: deviceFavoriteKey(row),
    failReads: true,
  });
  expect(mount.state.layout).toBe("grid");
  harness.failReads = false;
  mount.state.reconcileFavorites([row]);
  await flush();
  expect(mount.state.layout).toBe("list");
  expect(mount.state.favorites).toEqual(new Set([deviceFavoriteKey(row)]));
});

it("keeps a failed layout write dirty and retries it", async () => {
  const mount = await setup();
  harness.failWrites = true;
  mount.state.toggleLayout();
  await flush();
  expect(harness.values.get(LAYOUT_KEY)).toBeUndefined();
  expect(mount.state.layout).toBe("list");
  harness.failWrites = false;
  activate();
  await flush();
  expect(harness.values.get(LAYOUT_KEY)).toBe("list");
});

it("keeps a failed favorite write dirty and retries it", async () => {
  const row = savedRow("A");
  const mount = await setup();
  mount.state.reconcileFavorites([row]);
  await flush();
  harness.failWrites = true;
  mount.state.toggleFavorite(row);
  await flush();
  expect(harness.values.get(FAVORITES_KEY)).toBeUndefined();
  harness.failWrites = false;
  activate();
  await flush();
  expect(harness.values.get(FAVORITES_KEY)).toBe(deviceFavoriteKey(row));
});

it("writes the latest value when a change arrives during a write", async () => {
  const mount = await setup();
  let release!: () => void;
  harness.writeGate = new Promise<void>((resolve) => {
    release = resolve;
  });
  mount.state.toggleLayout();
  mount.state.toggleLayout();
  release();
  await flush();
  expect(mount.state.layout).toBe("grid");
  expect(harness.values.get(LAYOUT_KEY)).toBe("grid");
});
