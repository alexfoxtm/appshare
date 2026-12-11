import { expect, it } from "vite-plus/test";

import { parseSavedMacs } from "./savedMacs";

it("keeps only the stable id and the visible label", () => {
  expect(
    parseSavedMacs(
      JSON.stringify([
        { peer: "p1", macId: "mac-1", name: "Studio", fingerprint: "secret" },
        { peer: "p2", macId: "mac-2", name: "  " },
        { peer: "p3", macId: "mac-1", name: "Duplicate" },
        { peer: "p4", name: "No id" },
        { macId: 42, name: "Not a string" },
      ]),
    ),
  ).toEqual([
    { macId: "mac-1", name: "Studio" },
    { macId: "mac-2", name: "Saved Mac" },
  ]);
});

it("fails closed on malformed native JSON", () => {
  expect(parseSavedMacs("{not json")).toEqual([]);
  expect(parseSavedMacs(undefined)).toEqual([]);
  expect(parseSavedMacs(JSON.stringify({ macId: "mac-1" }))).toEqual([]);
});
