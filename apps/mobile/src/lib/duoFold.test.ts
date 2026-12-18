import { expect, test } from "vite-plus/test";

import { duoFoldPage, foldHinge } from "./duoFold";
import type { ReservedRegion } from "./reserved-regions";

const book = { width: 951, height: 669 };
const bookFold: ReservedRegion = { kind: "division", x: 455.5, y: 0, width: 40, height: 669 };
const laptop = { width: 669, height: 951 };
const laptopFold: ReservedRegion = { kind: "division", x: 0, y: 455.5, width: 669, height: 40 };

test("the book pose keeps a card on the leading page", () => {
  expect(duoFoldPage({ window: book, regions: [bookFold] })).toEqual({
    x: 0,
    y: 0,
    width: 455.5,
    height: 669,
  });
});

test("the laptop pose keeps a card above the fold, where the keyboard is not", () => {
  expect(duoFoldPage({ window: laptop, regions: [laptopFold] })).toEqual({
    x: 0,
    y: 0,
    width: 669,
    height: 455.5,
  });
});

test("a leading page too narrow for the card gives way to the trailing one", () => {
  const narrow: ReservedRegion = { kind: "division", x: 180, y: 0, width: 40, height: 669 };
  expect(duoFoldPage({ window: book, regions: [narrow], minimumLeadingExtent: 320 })).toEqual({
    x: 220,
    y: 0,
    width: 731,
    height: 669,
  });
  // Without the minimum the leading page still wins when it is the larger one.
  expect(duoFoldPage({ window: book, regions: [narrow] })).toEqual({
    x: 0,
    y: 0,
    width: 180,
    height: 669,
  });
});

test("open flat, the cover and occlusions leave the whole window", () => {
  expect(duoFoldPage({ window: book, regions: [] })).toBeNull();
  expect(
    duoFoldPage({
      window: book,
      regions: [{ kind: "occlusion", x: 900, y: 0, width: 51, height: 40 }],
    }),
  ).toBeNull();
  // A region spanning both axes is a pane, not a hinge.
  expect(
    duoFoldPage({
      window: book,
      regions: [{ kind: "division", x: 100, y: 100, width: 700, height: 500 }],
    }),
  ).toBeNull();
});

test("a region is clipped to the window before it is judged", () => {
  expect(foldHinge(book, [{ kind: "division", x: -20, y: 0, width: 60, height: 900 }])).toEqual({
    orientation: "vertical",
    x: 0,
    y: 0,
    width: 40,
    height: 669,
  });
});

test("an empty window has no fold", () => {
  expect(foldHinge({ width: 0, height: 0 }, [bookFold])).toBeNull();
});
