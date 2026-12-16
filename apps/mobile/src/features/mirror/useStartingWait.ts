import { useEffect, useState } from "react";

import type { ShareState } from "../../../modules/appshare-mirror/src/index.ts";
import { START_NO_PICTURE_MS } from "./mirrorStatusModel.ts";

/**
 * Age of the current first-picture wait in milliseconds: 0 whenever no start
 * is pending. It follows the published `starting` phase only, so a picture
 * that stopped changing (already `sharing`) never starts it, and a display,
 * desktop or resolution switch inside the wait keeps the same count. It ticks
 * once a second until the last staged line, then stops; a late picture simply
 * ends it.
 */
export function useStartingWait(share: ShareState | null): number {
  const starting = share?.phase === "starting";
  const [elapsed, setElapsed] = useState(0);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the clock is the external system: age the wait while a start is pending
  useEffect(() => {
    if (!starting) {
      setElapsed(0);
      return;
    }
    const began = Date.now();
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
