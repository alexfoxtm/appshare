import type { WindowArtwork, WindowChoice } from "./types.ts";

/**
 * The drawable icon for one row. The Mac sends one icon for the first window of
 * an app name, so every row with an equal app name shares it; a row whose app
 * has no icon keeps its symbol. Pure: the caller holds the live artwork.
 */
export function windowArtworkUri(
  artworks: readonly WindowArtwork[],
  choices: readonly WindowChoice[],
  choice: WindowChoice,
): string | undefined {
  const byChoice = new Map(artworks.map((art) => [art.choiceId, art.uri]));
  for (const candidate of choices) {
    if (candidate.app !== choice.app) continue;
    const uri = byChoice.get(candidate.id);
    if (uri !== undefined) return uri;
  }
  return undefined;
}
