import { expect, test } from "vite-plus/test";

import { createProjectGlyphTiles, type ProjectGlyphOutcome } from "./projectGlyphTiles";

const emojiKey = JSON.stringify(["emoji", "🦊"]);
const monogramKey = JSON.stringify(["monogram", "AS", "blue"]);
const keyFor = (emoji: string) => JSON.stringify(["emoji", emoji]);

const outcomes: ReadonlyArray<{ readonly name: string; readonly outcome: ProjectGlyphOutcome }> = [
  { name: "resolved", outcome: { status: "resolved", uri: "data:image/png;base64,AAAA" } },
  { name: "rejected", outcome: { status: "rejected" } },
];

test("a second begin joins the pending tile", () => {
  const tiles = createProjectGlyphTiles();
  const first = tiles.begin(emojiKey);
  const second = tiles.begin(emojiKey);
  expect(second).toBe(first);
  expect(second.promise).toBe(first.promise);
  expect(tiles.peek(emojiKey)).toBe(first);
});

test.each(outcomes)("a $name tile settles once and its key begins fresh", async ({ outcome }) => {
  const tiles = createProjectGlyphTiles();
  const first = tiles.begin(emojiKey);
  const settled = first.promise.then(
    (uri) => ({ uri }),
    () => ({ uri: null }),
  );
  tiles.settle(emojiKey, outcome);
  await expect(settled).resolves.toEqual({
    uri: outcome.status === "resolved" ? outcome.uri : null,
  });
  expect(tiles.peek(emojiKey)).toBeUndefined();
  expect(tiles.settledUrl(emojiKey)).toBe(outcome.status === "resolved" ? outcome.uri : undefined);
  expect(tiles.begin(emojiKey)).not.toBe(first);
});

test("distinct keys are independent", async () => {
  const tiles = createProjectGlyphTiles();
  const emoji = tiles.begin(emojiKey);
  const monogram = tiles.begin(monogramKey);
  expect(tiles.peek(emojiKey)).toBe(emoji);
  expect(tiles.peek(monogramKey)).toBe(monogram);
  const rejected = emoji.promise.catch(() => undefined);
  tiles.settle(emojiKey, { status: "rejected" });
  await rejected;
  expect(tiles.peek(emojiKey)).toBeUndefined();
  expect(tiles.peek(monogramKey)).toBe(monogram);
});

test("the settled URL cache evicts the oldest entry", () => {
  const tiles = createProjectGlyphTiles({ maxSettledUrls: 2 });
  for (const emoji of ["🦊", "🐙", "🦉"]) {
    const key = keyFor(emoji);
    tiles.begin(key);
    tiles.settle(key, { status: "resolved", uri: `data:image/png;base64,${emoji}` });
  }
  expect(tiles.settledUrl(keyFor("🦊"))).toBeUndefined();
  expect(tiles.settledUrl(keyFor("🐙"))).toBe("data:image/png;base64,🐙");
  expect(tiles.settledUrl(keyFor("🦉"))).toBe("data:image/png;base64,🦉");
});

test("reading a settled URL keeps it newer than an unread one", () => {
  const tiles = createProjectGlyphTiles({ maxSettledUrls: 2 });
  for (const emoji of ["🦊", "🐙"]) {
    const key = keyFor(emoji);
    tiles.begin(key);
    tiles.settle(key, { status: "resolved", uri: `data:image/png;base64,${emoji}` });
  }
  expect(tiles.settledUrl(keyFor("🦊"))).toBe("data:image/png;base64,🦊");
  const owl = keyFor("🦉");
  tiles.begin(owl);
  tiles.settle(owl, { status: "resolved", uri: "data:image/png;base64,🦉" });
  expect(tiles.settledUrl(keyFor("🐙"))).toBeUndefined();
  expect(tiles.settledUrl(keyFor("🦊"))).toBe("data:image/png;base64,🦊");
});
