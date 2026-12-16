import { useEffect, useState } from "react";

import type { ShareState } from "../../../modules/appshare-mirror/src/index.ts";
import { START_NO_PICTURE_MS } from "./mirrorStatusModel.ts";

/**
 * Age of the current first-picture wait: 0 whenever no start is pending. It follows the
 * published `starting` phase only (a display, desktop or resolution switch keeps the count),
 * ticks once a second until the last staged line, then stops; a late picture ends it.
 */
export function useStartingWait(share: ShareState | null): number {
  const starting = share?.phase === "starting";
  const [elapsed, setElapsed] = useState(0);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the clock is the external system: age the wait while a start is pending
  useEffect(() => {
    if (!starting) return;
    const began = Date.now();
    // oxlint-disable-next-line react/set-state-in-effect -- resets the age at the start; the first interval tick is a second away
    setElapsed(0);
    const timer = setInterval(() => {
      const age = Date.now() - began;
      setElapsed(age);
      if (age >= START_NO_PICTURE_MS) clearInterval(timer);
    }, 1_000);
    return () => clearInterval(timer);
  }, [starting]);
  return starting ? elapsed : 0;
}
