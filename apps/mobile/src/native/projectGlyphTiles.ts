/**
 * Bookkeeping for project chip glyph rasterizations.
 *
 * A tile is the pending rasterization for one glyph key: concurrent requests for
 * the same key share its promise. A settled tile is removed, so the key's atom
 * cache is the only thing a later request can join.
 */

export interface ProjectGlyphTile<Glyph> {
  readonly key: string;
  readonly glyph: Glyph;
  readonly promise: Promise<string>;
  readonly resolve: (uri: string) => void;
  readonly reject: () => void;
}

export interface ProjectGlyphTileBegin<Glyph> {
  readonly tile: ProjectGlyphTile<Glyph>;
  /** True when a pending tile for the key was joined instead of created. */
  readonly joined: boolean;
}

export type ProjectGlyphTileOutcome =
  | { readonly status: "resolved"; readonly uri: string }
  | { readonly status: "rejected" };

export interface ProjectGlyphTiles<Glyph> {
  readonly begin: (key: string, glyph: Glyph) => ProjectGlyphTileBegin<Glyph>;
  readonly settle: (key: string, outcome: ProjectGlyphTileOutcome) => void;
  readonly peek: (key: string) => ProjectGlyphTile<Glyph> | undefined;
}

export function createProjectGlyphTiles<Glyph>(): ProjectGlyphTiles<Glyph> {
  const tiles = new Map<string, ProjectGlyphTile<Glyph>>();

  const begin = (key: string, glyph: Glyph): ProjectGlyphTileBegin<Glyph> => {
    const existing = tiles.get(key);
    if (existing !== undefined) return { tile: existing, joined: true };

    let resolve!: (uri: string) => void;
    let reject!: () => void;
    const promise = new Promise<string>((done, fail) => {
      resolve = done;
      reject = fail;
    });
    const tile: ProjectGlyphTile<Glyph> = { key, glyph, promise, resolve, reject };
    tiles.set(key, tile);
    return { tile, joined: false };
  };

  const settle = (key: string, outcome: ProjectGlyphTileOutcome): void => {
    const tile = tiles.get(key);
    if (tile === undefined) return;
    // Remove first: a begin from a promise callback must never join a settled tile.
    tiles.delete(key);
    if (outcome.status === "resolved") tile.resolve(outcome.uri);
    else tile.reject();
  };

  const peek = (key: string): ProjectGlyphTile<Glyph> | undefined => tiles.get(key);

  return { begin, settle, peek };
}
