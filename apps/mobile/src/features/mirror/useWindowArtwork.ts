/**
 * The pictures of one live window list, held outside React state: an icon or
 * a still arrives while the list is on screen, and each row's slot subscribes
 * for itself so only the rows that show it draw again. One entry per
 * (choice, kind): a row's still never replaces its icon, and an icon never
 * lends itself as a still.
 */

import { useEffect, useMemo } from "react";

import { getAppShareMirror } from "../../../modules/appshare-mirror/src/index.ts";
import type { WindowArtwork } from "../../../modules/appshare-mirror/src/index.ts";

export type WindowArtworkStore = {
  readonly subscribe: (listener: () => void) => () => void;
  readonly icons: () => readonly WindowArtwork[];
  readonly add: (arrived: readonly WindowArtwork[]) => void;
  /** Icons already painted once, so a row that search brings back shows no placeholder. */
  readonly painted: Set<string>;
};

function createWindowArtworkStore(offerId: string | null): WindowArtworkStore {
  const listeners = new Set<() => void>();
  let icons: readonly WindowArtwork[] = [];
  return {
    painted: new Set(),
    subscribe: (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    icons: () => icons,
    add: (arrived) => {
      const fresh = arrived.filter(
        (art) =>
          art.offerId === offerId &&
          !icons.some((held) => held.choiceId === art.choiceId && held.kind === art.kind),
      );
      if (fresh.length === 0) return;
      icons = [...icons, ...fresh];
      for (const listener of listeners) listener();
    },
  };
}

/**
 * Native never says it cleared its icons, so this drops them with the offer: a
 * new one starts empty, and null (a pick, Stop, a lost link) holds none.
 */
export function useWindowArtwork(offerId: string | null): WindowArtworkStore {
  const artwork = useMemo(() => createWindowArtworkStore(offerId), [offerId]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- listens to the native module for this list's icons while it is on screen
  useEffect(() => {
    if (offerId === null) return;
    const api = getAppShareMirror();
    const subscription = api.addListener("onWindowArtwork", (icon) => artwork.add([icon]));
    // Icons can beat this mount: native keeps them for the live list.
    api.getWindowArtwork?.().then(artwork.add, () => {});
    return () => subscription.remove();
  }, [artwork, offerId]);
  return artwork;
}
