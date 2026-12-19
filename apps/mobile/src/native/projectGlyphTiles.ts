import type { ProjectIconColor } from "@t3tools/contracts";

import type { ProjectIconGlyph } from "../lib/projectIcon";

export interface ProjectGlyphTile {
  readonly key: string;
  readonly glyph: ProjectIconGlyph;
  readonly promise: Promise<string>;
  readonly resolve: (uri: string) => void;
  readonly reject: () => void;
}

export type ProjectGlyphOutcome =
  | { readonly status: "resolved"; readonly uri: string }
  | { readonly status: "rejected" };

const PROJECT_GLYPH_SETTLED_URL_MAX = 32;

function decodeProjectGlyphKey(key: string): ProjectIconGlyph {
  const [kind, text, color] = JSON.parse(key) as [string, string, ProjectIconColor];
  return kind === "emoji" ? { kind: "emoji", emoji: text } : { kind: "monogram", text, color };
}

/**
 * Tracks the glyphs waiting to be rasterized and keeps a small cache of settled
 * data URLs. The cache is what survives an atom node: atoms are not kept alive,
 * so a glyph read again after its atom is evicted is served here instead of
 * being rasterized from scratch.
 */
export function createProjectGlyphTiles(options?: { readonly maxSettledUrls?: number }) {
  const maxSettledUrls = options?.maxSettledUrls ?? PROJECT_GLYPH_SETTLED_URL_MAX;
  const tiles = new Map<string, ProjectGlyphTile>();
  const settledUrls = new Map<string, string>();

  const rememberSettledUrl = (key: string, uri: string) => {
    settledUrls.delete(key);
    settledUrls.set(key, uri);
    while (settledUrls.size > maxSettledUrls) {
      const oldest = settledUrls.keys().next().value;
      if (oldest === undefined) break;
      settledUrls.delete(oldest);
    }
  };

  return {
    begin(key: string): ProjectGlyphTile {
      const existing = tiles.get(key);
      if (existing) return existing;
      let resolve!: (uri: string) => void;
      let reject!: () => void;
      const promise = new Promise<string>((done, fail) => {
        resolve = done;
        reject = fail;
      });
      const tile = { key, glyph: decodeProjectGlyphKey(key), promise, resolve, reject };
      tiles.set(key, tile);
      return tile;
    },
    settle(key: string, outcome: ProjectGlyphOutcome): void {
      const tile = tiles.get(key);
      if (!tile) return;
      tiles.delete(key);
      if (outcome.status === "resolved") {
        rememberSettledUrl(key, outcome.uri);
        tile.resolve(outcome.uri);
      } else {
        tile.reject();
      }
    },
    peek(key: string): ProjectGlyphTile | undefined {
      return tiles.get(key);
    },
    settledUrl(key: string): string | undefined {
      const uri = settledUrls.get(key);
      if (uri === undefined) return undefined;
      settledUrls.delete(key);
      settledUrls.set(key, uri);
      return uri;
    },
  };
}
