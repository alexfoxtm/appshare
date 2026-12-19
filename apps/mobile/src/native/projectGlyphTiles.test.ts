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

const glyphCases = [
  {
    name: "an emoji",
    key: emojiKey,
    glyph: { kind: "emoji", emoji: "🦊" },
  },
  {
    name: "a monogram",
    key: monogramKey,
    glyph: { kind: "monogram", text: "AS", color: "blue" },
  },
] as const;

test.each(glyphCases)("begin decodes $name from its key", ({ key, glyph }) => {
  expect(createProjectGlyphTiles().begin(key).glyph).toEqual(glyph);
});

test.each(outcomes)("settling an unknown key is a no-op ($name)", ({ outcome }) => {
  const tiles = createProjectGlyphTiles();
  tiles.settle(emojiKey, outcome);
  expect(tiles.peek(emojiKey)).toBeUndefined();
  expect(tiles.settledUrl(emojiKey)).toBeUndefined();
});

const repeatedSettleCases: ReadonlyArray<{
  readonly name: string;
  readonly first: ProjectGlyphOutcome;
  readonly second: ProjectGlyphOutcome;
  readonly settledUrl: string | undefined;
}> = [
  {
    name: "a resolved repeat keeps the first URL",
    first: { status: "resolved", uri: "data:image/png;base64,FIRST" },
    second: { status: "resolved", uri: "data:image/png;base64,SECOND" },
    settledUrl: "data:image/png;base64,FIRST",
  },
  {
    name: "a rejected repeat keeps the resolved URL",
    first: { status: "resolved", uri: "data:image/png;base64,FIRST" },
    second: { status: "rejected" },
    settledUrl: "data:image/png;base64,FIRST",
  },
  {
    name: "a resolved repeat after a rejection is not cached",
    first: { status: "rejected" },
    second: { status: "resolved", uri: "data:image/png;base64,SECOND" },
    settledUrl: undefined,
  },
];

test.each(repeatedSettleCases)(
  "settling a key twice: $name",
  async ({ first, second, settledUrl }) => {
    const tiles = createProjectGlyphTiles();
    const tile = tiles.begin(emojiKey);
    const outcome = tile.promise.then(
      (uri) => ({ uri }),
      () => ({ uri: null }),
    );
    tiles.settle(emojiKey, first);
    await expect(outcome).resolves.toEqual({
      uri: first.status === "resolved" ? first.uri : null,
    });
    tiles.settle(emojiKey, second);
    expect(tiles.peek(emojiKey)).toBeUndefined();
    expect(tiles.settledUrl(emojiKey)).toBe(settledUrl);
  },
);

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

test("the default settled URL cache keeps 32 entries and evicts the oldest", () => {
  const tiles = createProjectGlyphTiles();
  for (let index = 0; index < 33; index += 1) {
    const key = keyFor(`glyph-${index}`);
    tiles.begin(key);
    tiles.settle(key, { status: "resolved", uri: `uri-${index}` });
  }
  expect(tiles.settledUrl(keyFor("glyph-0"))).toBeUndefined();
  expect(tiles.settledUrl(keyFor("glyph-1"))).toBe("uri-1");
  expect(tiles.settledUrl(keyFor("glyph-32"))).toBe("uri-32");
});

test("a fresh settle for a cached key replaces its URL and makes it newest", () => {
  const tiles = createProjectGlyphTiles({ maxSettledUrls: 2 });
  const fox = keyFor("🦊");
  const octopus = keyFor("🐙");
  const owl = keyFor("🦉");
  for (const [key, uri] of [
    [fox, "fox-1"],
    [octopus, "octopus"],
  ] as const) {
    tiles.begin(key);
    tiles.settle(key, { status: "resolved", uri });
  }
  tiles.begin(fox);
  tiles.settle(fox, { status: "resolved", uri: "fox-2" });
  tiles.begin(owl);
  tiles.settle(owl, { status: "resolved", uri: "owl" });
  expect(tiles.settledUrl(octopus)).toBeUndefined();
  expect(tiles.settledUrl(fox)).toBe("fox-2");
  expect(tiles.settledUrl(owl)).toBe("owl");
});
