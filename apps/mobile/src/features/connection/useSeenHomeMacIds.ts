import { useNavigation } from "@react-navigation/native";
import { useCallback, useEffect, useRef, useState } from "react";
import { AppState } from "react-native";

import {
  getAppShareMirror,
  type ConnectionState,
  type Mac,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { SeenMacIdentities } from "./savedMacReachability";

/**
 * Authenticated sightings of saved Macs, for the Devices list reachability.
 *
 * Two identity-bearing sources, both keyed by the same IDs the pairing
 * records use — never Bonjour names, which stay out of this set entirely:
 *
 * - the mirror catalog (`getMacs` / `onMacsChanged`): rows that are both
 *   `paired` (this device holds the Mac's pinned key) and `online`;
 * - the live route (`getConnectionState`): a `connected` or `reconnecting`
 *   route names the saved `macId` the handshake proved. `connecting` is
 *   excluded on purpose: it names the requested pairing, not a sighting.
 *   `closed` and `idle` prove nothing either.
 *
 * Native `getMacs` still returns `[]` on both platforms (round 3: "Saved
 * Macs first, then found Macs, each Mac once"), so today the live route is
 * the only populated source and an idle Devices list honestly reads
 * "Not seen". When the native catalog lands, this hook picks it up with no
 * caller change.
 */

// The alphabet the pairing store enforces for its records
// (`homePairing.ts`): only comparable IDs enter the set, never labels.
const MAC_ID = /^[0-9A-HJKMNP-TV-Z]{16}$/;

function catalogIds(macs: readonly Mac[] | null | undefined, into: Set<string>) {
  if (!Array.isArray(macs)) return;
  for (const mac of macs) {
    if (
      mac?.paired === true &&
      mac?.online === true &&
      typeof mac?.id === "string" &&
      MAC_ID.test(mac.id)
    ) {
      into.add(mac.id);
    }
  }
}

function liveId(state: ConnectionState | null | undefined): string | null {
  if (state?.phase !== "connected" && state?.phase !== "reconnecting") return null;
  const macId = state.macId;
  return typeof macId === "string" && MAC_ID.test(macId) ? macId : null;
}

/** Identity-bearing sightings only; empty while not observing. */
export function useSeenHomeMacIds(): SeenMacIdentities {
  const navigation = useNavigation();
  const [seen, setSeen] = useState<SeenMacIdentities>(() => new Set());
  const generation = useRef(0);

  const refresh = useCallback(async () => {
    const request = ++generation.current;
    if (!navigation.isFocused() || AppState.currentState !== "active") return;
    const api = getAppShareMirror();
    const [macs, live] = await Promise.all([
      api.getMacs().catch(() => null),
      api.getConnectionState().catch(() => null),
    ]);
    if (
      request !== generation.current ||
      !navigation.isFocused() ||
      AppState.currentState !== "active"
    ) {
      return;
    }
    const next = new Set<string>();
    catalogIds(macs, next);
    const id = liveId(live);
    if (id !== null) next.add(id);
    setSeen(next);
  }, [navigation]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- native sightings arrive at the event boundary; blur/background retire them immediately
  useEffect(() => {
    let mounted = true;
    const api = getAppShareMirror();
    const invalidate = () => {
      generation.current++;
      if (mounted) setSeen(new Set());
    };
    const macsEvent = api.addListener("onMacsChanged", () => void refresh());
    const connectionEvent = api.addListener("onConnectionStateChanged", () => void refresh());
    const blur = navigation.addListener("blur", invalidate);
    const focus = navigation.addListener("focus", () => void refresh());
    const app = AppState.addEventListener("change", (state) => {
      if (state === "active") void refresh();
      else invalidate();
    });
    void refresh();
    return () => {
      mounted = false;
      macsEvent.remove();
      connectionEvent.remove();
      blur();
      focus();
      app.remove();
    };
  }, [navigation, refresh]);

  return seen;
}
