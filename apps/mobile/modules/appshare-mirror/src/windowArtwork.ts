import type { WindowArtwork, WindowChoice } from "./types.ts";

/**
 * The drawable icon for one row. The Mac sends one icon for the first window of
 * an app name, so every row with an equal app name shares it; a row whose app
 * has no icon keeps its symbol. A still never lends: it is one window's own
 * picture. Pure: the caller holds the live artwork.
 */
export function windowArtworkUri(
  artworks: readonly WindowArtwork[],
  choices: readonly WindowChoice[],
  choice: WindowChoice,
): string | undefined {
  const byChoice = new Map(
    artworks.filter((art) => art.kind === "icon").map((art) => [art.choiceId, art.uri]),
  );
  for (const candidate of choices) {
    if (candidate.app !== choice.app) continue;
    const uri = byChoice.get(candidate.id);
    if (uri !== undefined) return uri;
  }
  return undefined;
}

/**
 * The drawable still for one exact row. The Mac captures one window per
 * choice, so only the row with that choice id draws it; an icon for the same
 * row is untouched. Pure: the caller holds the live artwork.
 */
export function windowStillUri(
  artworks: readonly WindowArtwork[],
  choice: WindowChoice,
): string | undefined {
  return artworks.find((art) => art.kind === "still" && art.choiceId === choice.id)?.uri;
}
