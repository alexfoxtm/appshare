import { expect, it } from "vite-plus/test";

import {
  countReachableSavedMacs,
  deriveSeenMacIds,
  isSavedMacReachable,
} from "./savedMacReachability";

const studio = { macId: "0123456789ABCDEF", name: "Mac Studio" };
const twin = { macId: "ABCDEFGHJKMNPQRS", name: "Mac Studio" };

const readyNamed = {
  phase: "ready",
  names: ["AppShare on Mac Studio"],
  unnamedCount: 0,
} as const;

it("marks a saved Mac reachable only when its exact identity was seen", () => {
  expect(isSavedMacReachable(studio, new Set(["0123456789ABCDEF"]))).toBe(true);
  expect(isSavedMacReachable(studio, new Set())).toBe(false);
  expect(isSavedMacReachable(studio, new Set(["ABCDEFGHJKMNPQRS"]))).toBe(false);
});

it("never matches by name: a same-named twin with another identity stays not seen", () => {
  const seen = new Set(["0123456789ABCDEF"]);
  expect(isSavedMacReachable(studio, seen)).toBe(true);
  // Same display name, different authenticated identity.
  expect(isSavedMacReachable(twin, seen)).toBe(false);
});

it("derives no identities from discovery names alone", () => {
  const seen = deriveSeenMacIds({ discovery: { ...readyNamed, names: [...readyNamed.names] } });
  expect([...seen]).toEqual([]);
  expect(isSavedMacReachable(studio, seen)).toBe(false);
  expect(isSavedMacReachable(twin, seen)).toBe(false);
});

it("derives no identities before any discovery runs", () => {
  expect([...deriveSeenMacIds({ discovery: null })]).toEqual([]);
});

it("passes through only explicitly authenticated identities", () => {
  const authenticated = new Set(["0123456789ABCDEF"]);
  const seen = deriveSeenMacIds({
    discovery: { phase: "searching", names: [], unnamedCount: 0 },
    authenticatedIds: authenticated,
  });
  expect(seen).toBe(authenticated);
  expect(isSavedMacReachable(studio, seen)).toBe(true);
});

it("counts reachable rows by exact identity", () => {
  const rows = [studio, twin];
  expect(countReachableSavedMacs(rows, new Set())).toBe(0);
  expect(countReachableSavedMacs(rows, new Set(["0123456789ABCDEF"]))).toBe(1);
  expect(countReachableSavedMacs(rows, new Set(["0123456789ABCDEF", "ABCDEFGHJKMNPQRS"]))).toBe(2);
});
