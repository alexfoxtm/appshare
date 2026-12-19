import { describe, expect, it } from "vite-plus/test";

import { createProjectGlyphTiles, type ProjectGlyphTiles } from "./projectGlyphTiles";

type TileCase = {
  readonly name: string;
  readonly run: (tiles: ProjectGlyphTiles<string>) => Promise<void>;
};

const cases: ReadonlyArray<TileCase> = [
  {
    name: "a second begin joins the pending tile",
    run: async (tiles) => {
      const first = tiles.begin("emoji:🙂", "🙂");
      const second = tiles.begin("emoji:🙂", "🙂");

      expect(first.joined).toBe(false);
      expect(second.joined).toBe(true);
      expect(second.tile).toBe(first.tile);
      expect(tiles.peek("emoji:🙂")).toBe(first.tile);
    },
  },
  {
    name: "settle removes the tile and resolves its promise",
    run: async (tiles) => {
      const { tile } = tiles.begin("monogram:AB", "AB");

      tiles.settle("monogram:AB", { status: "resolved", uri: "data:image/png;base64,AA==" });

      expect(tiles.peek("monogram:AB")).toBeUndefined();
      await expect(tile.promise).resolves.toBe("data:image/png;base64,AA==");
    },
  },
  {
    name: "a settled key begins a fresh tile",
    run: async (tiles) => {
      const first = tiles.begin("emoji:🚀", "🚀");
      tiles.settle("emoji:🚀", { status: "resolved", uri: "data:image/png;base64,BB==" });

      const second = tiles.begin("emoji:🚀", "🚀");

      expect(second.joined).toBe(false);
      expect(second.tile).not.toBe(first.tile);
      expect(second.tile.promise).not.toBe(first.tile.promise);
      expect(tiles.peek("emoji:🚀")).toBe(second.tile);
    },
  },
  {
    name: "a rejected key begins a fresh tile",
    run: async (tiles) => {
      const first = tiles.begin("monogram:CD", "CD");
      const rejection = expect(first.tile.promise).rejects.toThrow();

      tiles.settle("monogram:CD", { status: "rejected" });
      await rejection;

      expect(tiles.peek("monogram:CD")).toBeUndefined();
      const second = tiles.begin("monogram:CD", "CD");
      expect(second.joined).toBe(false);
      expect(second.tile).not.toBe(first.tile);
    },
  },
  {
    name: "distinct keys are independent",
    run: async (tiles) => {
      const first = tiles.begin("emoji:🌱", "🌱");
      const second = tiles.begin("emoji:🔥", "🔥");

      expect(first.tile).not.toBe(second.tile);

      tiles.settle("emoji:🌱", { status: "resolved", uri: "data:image/png;base64,CC==" });

      expect(tiles.peek("emoji:🌱")).toBeUndefined();
      expect(tiles.peek("emoji:🔥")).toBe(second.tile);
    },
  },
];

describe("projectGlyphTiles", () => {
  it.each(cases)("$name", async ({ run }) => {
    await run(createProjectGlyphTiles<string>());
  });
});
