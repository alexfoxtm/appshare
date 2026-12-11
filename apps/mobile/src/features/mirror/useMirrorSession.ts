/**
 * Subscribes the Mirror route to the existing connected session (§4.1–§4.3).
 *
 * Every module event has a matching getter, so a screen that mounts late
 * reads the current value on mount and then follows events. This hook owns
 * no connection of its own: connect, pairing and discovery stay with the
 * sibling product lane. It only mirrors what the contract already exposes.
 *
 * No fake APIs: Spaces, input-mode and key send are absent from `Sources`,
 * so the UI omits them (backlog note in the design receipt) instead of
 * inventing data.
 */

import { useCallback, useEffect, useState } from "react";

import {
  getAppShareMirror,
  isMirrorError,
  type ConnectionState,
  type ShareState,
  type Sources,
  type WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";

export type MirrorSessionSnapshot = {
  readonly connection: ConnectionState | null;
  readonly sources: Sources | null;
  readonly share: ShareState | null;
  readonly loading: boolean;
  /** Safe-to-show line, or null. */
  readonly error: string | null;
  readonly unavailableNotice: string | null;
};

const emptySources: Sources = {
  screen: { offered: false, displays: [] },
  window: { offered: false },
  siblings: [],
};

function toMessage(value: unknown): string {
  if (isMirrorError(value)) return value.message;
  return value instanceof Error ? value.message : "Something went wrong.";
}

export function useMirrorSession(macId: string) {
  const [snapshot, setSnapshot] = useState<MirrorSessionSnapshot>({
    connection: null,
    sources: null,
    share: null,
    loading: true,
    error: null,
    unavailableNotice: null,
  });

  useEffect(() => {
    let alive = true;
    let listeners: Array<{ remove: () => void }> = [];
    (async () => {
      try {
        const api = getAppShareMirror();
        const [connection, sources, share] = await Promise.all([
          api.getConnectionState(),
          api.getSources(),
          api.getShareState(),
        ]);
        if (!alive) return;
        setSnapshot({
          connection,
          sources,
          share,
          loading: false,
          error: null,
          unavailableNotice: unavailableLine(sources),
        });
        listeners = [
          api.addListener("onConnectionStateChanged", (connection) => {
            if (alive) {
              setSnapshot((prev) => ({ ...prev, connection }));
            }
          }),
          api.addListener("onSourcesChanged", (sources) => {
            if (alive) {
              setSnapshot((prev) => ({
                ...prev,
                sources,
                unavailableNotice: unavailableLine(sources),
              }));
            }
          }),
          api.addListener("onShareStateChanged", (share) => {
            if (alive) {
              setSnapshot((prev) => ({ ...prev, share }));
            }
          }),
        ];
      } catch (value) {
        if (alive) {
          setSnapshot((prev) => ({ ...prev, loading: false, error: toMessage(value) }));
        }
      }
    })();
    return () => {
      alive = false;
      for (const listener of listeners) listener.remove();
    };
  }, [macId]);

  const shareScreen = useCallback(async (displayId?: string) => {
    try {
      await getAppShareMirror().shareScreen(displayId ? { displayId } : undefined);
      return null;
    } catch (value) {
      return toMessage(value);
    }
  }, []);

  const shareWindowId = useCallback(async (windowId: number) => {
    try {
      await getAppShareMirror().shareWindowId({ windowId });
      return null;
    } catch (value) {
      return toMessage(value);
    }
  }, []);

  const requestWindowChoices = useCallback(
    async (opts?: { catalog?: "running" | "installed"; query?: string; page?: number }) => {
      const fallback: WindowOffer = {
        offerId: "",
        phase: "denied",
        catalog: opts?.catalog ?? "running",
        choices: [],
        page: 0,
        pageCount: 0,
      };
      try {
        return await getAppShareMirror().requestWindowChoices(opts);
      } catch {
        return fallback;
      }
    },
    [],
  );

  /** Disconnect first stops the share, then closes the connection. */
  const stopAndDisconnect = useCallback(async () => {
    try {
      const api = getAppShareMirror();
      await api.stopSharing();
      await api.disconnect();
      return null;
    } catch (value) {
      return toMessage(value);
    }
  }, []);

  const sources = snapshot.sources ?? emptySources;
  return { ...snapshot, sources, shareScreen, shareWindowId, requestWindowChoices, stopAndDisconnect };
}

function unavailableLine(sources: Sources): string | null {
  if (sources.unavailable === "macLocked") return "Mac is locked";
  if (sources.unavailable === "otherUserOnScreen") return "Another user is on screen";
  return null;
}
