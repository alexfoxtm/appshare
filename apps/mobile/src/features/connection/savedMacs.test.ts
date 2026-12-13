import { expect, it } from "vite-plus/test";

import { beginView, consumeView, deviceFavoriteKey, filterSavedMacRows } from "./savedMacs";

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

it("identifies same-name Macs by pairing identity, never by name", () => {
  const studioA = { ...studio, macId: "0123456789ABCDEF", revision: "r1" } as const;
  const studioB = { ...studio, macId: "ABCDEFGHJKMNPQRS", revision: "r2" } as const;
  // Favorites and view selections belong to one pairing, not to the shared name.
  expect(deviceFavoriteKey(studioA)).not.toBe(deviceFavoriteKey(studioB));
  const first = beginView(studioA, "screen");
  const second = beginView(studioB, "window");
  expect(consumeView(first)).toBe(false);
  expect(consumeView(second)).toBe(true);
  expect(
    filterSavedMacRows([studioA, studioB], {
      query: "mac studio",
      tab: "devices",
      favorites: new Set([deviceFavoriteKey(studioA)]),
    }),
  ).toEqual([studioA, studioB]);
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
