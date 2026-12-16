import { useNavigation } from "@react-navigation/native";
import { useLayoutEffect, useState } from "react";
import { AppState } from "react-native";

import { getAppShareMirror } from "../../../modules/appshare-mirror/src/index.ts";
import { readDisconnectName } from "../connection/savedMacsNative";
import type { MirrorSessionSnapshot } from "./useMirrorSession";

export type DisconnectName = {
  readonly name: string;
  readonly owner: string;
  readonly isCurrent: (owner: string | undefined) => boolean;
};

export function useMirrorDisconnectName(
  macId: string,
  revision: string,
  active: boolean,
  isRouteActive: () => boolean,
  session: MirrorSessionSnapshot,
) {
  const navigation = useNavigation();
  const [identity, setIdentity] = useState<DisconnectName | null>(null);
  const { connection, loading, error } = session;
  const owner =
    active && !loading && !error && connection?.phase === "connected" && connection.macId === macId
      ? connection.owner
      : undefined;

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- native connection and focus events can both change twice between renders
  useLayoutEffect(() => {
    // oxlint-disable-next-line react/set-state-in-effect -- the identity is a native read outside React; no render-time value to derive
    setIdentity(null);
    if (typeof macId !== "string" || !macId.trim() || typeof owner !== "string" || !owner.trim()) {
      return;
    }
    const api = getAppShareMirror();
    let generation = 0;
    let mounted = true;
    const refresh = async () => {
      if (!mounted) return;
      const read = ++generation;
      setIdentity(null);
      if (!isRouteActive()) return;
      const isCurrent = (candidate: string | undefined) =>
        read === generation && candidate === owner && isRouteActive();
      const name = await readDisconnectName({ macId, revision }, owner);
      if (!name || !isCurrent(owner)) return;
      const live = await api.getConnectionState().catch(() => null);
      if (live?.phase !== "connected" || live.macId !== macId || !isCurrent(live.owner)) return;
      setIdentity({ name, owner, isCurrent });
    };
    const invalidate = () => {
      generation++;
      setIdentity(null);
    };
    const connectionEvent = api.addListener("onConnectionStateChanged", (next) => {
      if (next.phase === "connected" && next.macId === macId && next.owner === owner) {
        void refresh();
      } else {
        invalidate();
      }
    });
    const blur = navigation.addListener("blur", invalidate);
    const focus = navigation.addListener("focus", () => void refresh());
    const app = AppState.addEventListener("change", (state) => {
      if (state === "active") void refresh();
      else invalidate();
    });
    void refresh();
    return () => {
      mounted = false;
      generation++;
      connectionEvent.remove();
      blur();
      focus();
      app.remove();
    };
  }, [macId, revision, owner, navigation, isRouteActive]);

  return identity?.owner === owner ? identity : null;
}
