import { Platform } from "react-native";
import { expect, it, vi } from "vite-plus/test";

import { savedMacActionInput, savedMacActions, type SavedMacActionInput } from "./savedMacActions";

// The one platform fact the list must never depend on. A parity test flips it
// between reads, so a stray platform branch in a label, id or order shows up.
const platform = vi.hoisted(() => ({ OS: "ios" as "ios" | "android" }));
vi.mock("react-native", () => ({ Platform: platform }));

const fullyCapable: SavedMacActionInput = {
  tab: "devices",
  busy: false,
  canOpen: true,
  canOpenTerminal: true,
  canSendFiles: true,
  canToggleFavorite: true,
  favorite: false,
  canForget: true,
};

const shape = (input: SavedMacActionInput) =>
  savedMacActions(input).map(({ id, label, group, destructive }) => ({
    id,
    label,
    group,
    destructive,
  }));

it("produces the same action ids, labels, casing and order on iOS and Android", () => {
  platform.OS = "ios";
  expect(Platform.OS).toBe("ios");
  const ios = shape(fullyCapable);
  platform.OS = "android";
  expect(Platform.OS).toBe("android");
  const android = shape(fullyCapable);

  expect(ios).toEqual(android);
  expect(ios.map((action) => action.id)).toEqual([
    "open",
    "terminal",
    "send-files",
    "favorite",
    "forget",
  ]);
  expect(ios.map((action) => action.label)).toEqual([
    "Start screen mirror",
    "Open Terminal",
    "Send files…",
    "Add to Favorites",
    "Forget",
  ]);
  // Sentence case on every row: no shouted section or action.
  for (const action of ios) {
    expect(action.label).not.toBe(action.label.toUpperCase());
  }
});

it("keeps the same order and grouping as availability and state change", () => {
  platform.OS = "android";
  expect(shape({ ...fullyCapable, tab: "windows", busy: true, favorite: true })).toEqual([
    { id: "open", label: "In use", group: "open", destructive: undefined },
    { id: "terminal", label: "Open Terminal", group: "open", destructive: undefined },
    { id: "send-files", label: "Send files…", group: "open", destructive: undefined },
    { id: "favorite", label: "Remove from Favorites", group: "manage", destructive: undefined },
    { id: "forget", label: "Forget", group: "destructive", destructive: true },
  ]);

  // A row that cannot open still manages and forgets in the same order.
  platform.OS = "ios";
  expect(
    shape({
      ...fullyCapable,
      canOpen: false,
      canOpenTerminal: false,
      canSendFiles: false,
      canForget: false,
    }),
  ).toEqual([
    { id: "favorite", label: "Add to Favorites", group: "manage", destructive: undefined },
  ]);
});

it("derives one row's availability the same way for every surface", () => {
  const base = {
    tab: "devices" as const,
    busy: false,
    viewable: true,
    canSendFiles: true,
    hasFavoriteToggle: true,
    favorite: false,
  };
  // A legacy pairing has no home transport: no Terminal and no Send files.
  expect(savedMacActionInput({ ...base, state: "saved", source: "legacy" })).toMatchObject({
    canOpen: true,
    canOpenTerminal: false,
    canSendFiles: false,
    canForget: true,
  });
  // A Network Mac is managed elsewhere: no Forget.
  expect(savedMacActionInput({ ...base, state: "saved", source: "network" })).toMatchObject({
    canOpen: true,
    canOpenTerminal: true,
    canForget: false,
  });
  // Not viewable or not saved: the open actions go, the star and Forget stay.
  for (const input of [
    { state: "saved" as const, source: "wifi" as const, viewable: false },
    { state: "re-pair-required" as const, source: "wifi" as const, viewable: true },
  ]) {
    expect(savedMacActionInput({ ...base, ...input })).toMatchObject({
      canOpen: false,
      canOpenTerminal: false,
      canSendFiles: false,
      canToggleFavorite: input.state === "saved",
      canForget: true,
    });
  }
});
