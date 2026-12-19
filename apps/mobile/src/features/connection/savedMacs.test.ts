import { expect, it } from "vite-plus/test";

import {
  beginSavedMacIntent,
  beginView,
  consumeView,
  deviceFavoriteKey,
  filterSavedMacRows,
  isOnlineNow,
  isSavedMacsSplitWidth,
  savedMacForRefusal,
  savedMacsCardWidth,
  savedMacsGridColumns,
  takeSavedMacIntent,
} from "./savedMacs";

const row = {
  macId: "0123456789ABCDEF",
  name: "Studio",
  source: "wifi",
  state: "saved",
  revision: "r1",
} as const;

it("consumes the displayed revision once, never a restored route", () => {
  const selection = beginView(row, "screen");
  expect(selection).toMatchObject({
    macId: row.macId,
    revision: "r1",
    macName: "Studio",
    intent: "screen",
  });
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

it("pairs cards in an even, adaptive grid and gives a lone card the row", () => {
  const grid = (availableWidth: number, cardCount: number, maxColumns?: number) =>
    savedMacsGridColumns({
      availableWidth,
      cardCount,
      layout: "grid",
      ...(maxColumns === undefined ? {} : { maxColumns }),
    });
  // The wide inner display: two cards share it, one card owns it.
  expect(grid(835, 2)).toBe(2);
  expect(grid(835, 1)).toBe(1);
  // The split's list pane on the Duo inner display and on a 1024-class iPad
  // still pairs two cards.
  expect(grid(407, 2)).toBe(2);
  expect(grid(450, 2)).toBe(2);
  expect(grid(486, 2)).toBe(2);
  // Wider rows add columns two at a time, never an odd one, and never more
  // columns than there are cards to fill.
  expect(grid(1400, 4)).toBe(4);
  expect(grid(1400, 3)).toBe(2);
  expect(grid(1120, 4)).toBe(4);
  // A narrow column keeps one.
  expect(grid(375, 3)).toBe(1);
  expect(grid(520, 3)).toBe(2);
  // A compact window caps the row at one even when its width would fit two.
  expect(grid(430, 3)).toBe(2);
  expect(grid(430, 3, 1)).toBe(1);
  // Unmeasured pairs instead of stacking.
  expect(grid(0, 3)).toBe(2);
  // The list is always one column.
  expect(savedMacsGridColumns({ availableWidth: 835, cardCount: 3, layout: "list" })).toBe(1);
});

it("sizes a card from the columns that fit, and nothing before a measurement", () => {
  expect(savedMacsCardWidth(835, 2)).toBe(407);
  expect(savedMacsCardWidth(835, 1)).toBe(835);
  expect(savedMacsCardWidth(0, 2)).toBeUndefined();
});

it("splits only where both panes stay readable: a regular, tall enough window", () => {
  // The Duo inner display and an iPad in either orientation.
  expect(isSavedMacsSplitWidth({ width: 951, height: 669 })).toBe(true);
  expect(isSavedMacsSplitWidth({ width: 1024, height: 768 })).toBe(true);
  expect(isSavedMacsSplitWidth({ width: 768, height: 1024 })).toBe(true);
  // A phone, portrait or landscape, stays one column.
  expect(isSavedMacsSplitWidth({ width: 375, height: 667 })).toBe(false);
  expect(isSavedMacsSplitWidth({ width: 852, height: 393 })).toBe(false);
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

it("names the saved Mac a refusal is about only when the list can", () => {
  const retired = { ...studio, state: "re-pair-required" } as const;
  expect(savedMacForRefusal("duplicate", [studio, retired])).toBe(studio);
  expect(savedMacForRefusal("re-pair-required", [studio, retired])).toBe(retired);
  // Two rows in the same state cannot be told apart: name neither.
  expect(savedMacForRefusal("duplicate", [studio, mini])).toBeNull();
  expect(savedMacForRefusal("re-pair-required", [studio])).toBeNull();
});

it("hands the saved list one intent exactly once", () => {
  const intent = beginSavedMacIntent({
    kind: "show",
    macId: studio.macId,
    revision: studio.revision,
  });
  expect(takeSavedMacIntent()).toBe(intent);
  expect(takeSavedMacIntent()).toBeNull();
});
