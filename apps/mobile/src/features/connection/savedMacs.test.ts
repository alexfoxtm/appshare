import { expect, it } from "vite-plus/test";

import { beginView, consumeView, deviceFavoriteKey, filterSavedMacRows, isOnlineNow } from "./savedMacs";

const row = {
  macId: "0123456789ABCDEF",
  name: "Studio",
  source: "wifi",
  state: "saved",
  revision: "r1",
} as const;

it("consumes the displayed revision once, never a restored route", () => {
  const selection = beginView(row, "screen");
  expect(selection).toMatchObject({ macId: row.macId, revision: "r1", intent: "screen" });
  expect(consumeView({ ...selection })).toBe(false);
  expect(consumeView(selection)).toBe(true);
  expect(consumeView(selection)).toBe(false);
});

it("refuses the old selection after a same-ID replacement", () => {
  const stale = beginView(row, "screen");
  const current = beginView(row, "window");
  expect(current.press).not.toBe(stale.press);
  expect(consumeView(stale)).toBe(false);
  expect(consumeView(current)).toBe(true);
});

const studio = { ...row, name: "Mac Studio" } as const;
const mini = {
  macId: "ABCDEFGHJKMNPQRS",
  name: "Mac mini",
  source: "wifi",
  state: "saved",
  revision: "r2",
} as const;

it("never merges a same-name nearby Mac into the saved list", () => {
  // Discovery labels are unauthenticated strings and are not an input here:
  // a saved Mac named like a nearby one stays its own trusted row.
  const unknownNearby = { ...studio, macId: "ABCDEFGHJKMNPQRS", revision: "r9" };
  expect(
    filterSavedMacRows([studio, unknownNearby], {
      query: "",
      tab: "devices",
      favorites: new Set(),
    }),
  ).toEqual([studio, unknownNearby]);
});

it("keeps the empty list and applies search and favorites unchanged", () => {
  expect(filterSavedMacRows([], { query: "", tab: "devices", favorites: new Set() })).toEqual([]);

  expect(
    filterSavedMacRows([studio, mini], {
      query: "  STUDIO ",
      tab: "devices",
      favorites: new Set(),
    }),
  ).toEqual([studio]);

  expect(
    filterSavedMacRows([studio, mini], {
      query: "",
      tab: "favorites",
      favorites: new Set([deviceFavoriteKey(studio)]),
    }),
  ).toEqual([studio]);

  // A favorites-only filter never drops a row from the devices tab.
  expect(
    filterSavedMacRows([studio, mini], {
      query: "",
      tab: "devices",
      favorites: new Set([deviceFavoriteKey(studio)]),
    }),
  ).toEqual([studio, mini]);
});

it("hides a saved nonfavorite from a favorites search miss", () => {
  // Searching Favorites for a saved nonfavorite is an empty favorites result,
  // not a missing saved Mac: the devices tab still finds it by the same query.
  expect(
    filterSavedMacRows([studio, mini], {
      query: "mini",
      tab: "favorites",
      favorites: new Set([deviceFavoriteKey(studio)]),
    }),
  ).toEqual([]);
  expect(
    filterSavedMacRows([studio, mini], {
      query: "mini",
      tab: "devices",
      favorites: new Set([deviceFavoriteKey(studio)]),
    }),
  ).toEqual([mini]);
  expect(
    filterSavedMacRows([studio, mini], {
      query: "studio",
      tab: "favorites",
      favorites: new Set([deviceFavoriteKey(studio)]),
    }),
  ).toEqual([studio]);
});

it("shows Online now only for the row's own peer, never a name", () => {
  const network = { ...studio, source: "network", peer: "peer-one" } as const;
  expect(isOnlineNow(network, new Set(["peer-one"]))).toBe(true);
  // A different peer online does not light this row.
  expect(isOnlineNow(network, new Set(["peer-two"]))).toBe(false);
  // The matching is by ID: a set built from the row's name is not presence.
  expect(isOnlineNow(network, new Set([network.name]))).toBe(false);
  // A row with no peer exposes none, even when a peer is online.
  expect(isOnlineNow(studio, new Set(["peer-one"]))).toBe(false);
  // A cleared set (blur, a failed read or a stopped engine) shows nothing.
  expect(isOnlineNow(network, null)).toBe(false);
  expect(isOnlineNow(network, new Set())).toBe(false);
  // Only a saved row may claim it.
  expect(isOnlineNow({ ...network, state: "re-pair-required" }, new Set(["peer-one"]))).toBe(false);
});
