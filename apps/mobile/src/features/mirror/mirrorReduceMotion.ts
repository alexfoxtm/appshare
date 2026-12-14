/**
 * The platform reduce-motion preference for Mirror zoom commands.
 *
 * Unknown counts as reduced motion: a zoom never animates before the platform
 * answers. A change delivered while the initial read is pending is newer than
 * that read, and a rejected read leaves the preference unknown.
 */

import { useEffect, useState } from "react";
import { AccessibilityInfo } from "react-native";

/** Whether a zoom command may animate; only a known "off" preference animates. */
export function zoomAnimated(reduceMotion: boolean | null): boolean {
  return reduceMotion === false;
}

/** The platform reduce-motion preference; null until the first read settles. */
export function useReduceMotion(): boolean | null {
  const [reduceMotion, setReduceMotion] = useState<boolean | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mirror the platform preference while the Mirror route is mounted
  useEffect(() => {
    let active = true;
    let receivedChange = false;
    const update = (enabled: boolean) => {
      if (!active) return;
      setReduceMotion(enabled === true);
    };
    let subscription: { remove(): void } | undefined;
    try {
      subscription = AccessibilityInfo.addEventListener("reduceMotionChanged", (enabled) => {
        receivedChange = true;
        update(enabled);
      });
    } catch {
      // An older platform without the event still gets the initial read.
    }
    // A change delivered while the initial read is pending is newer.
    void Promise.resolve()
      .then(() => AccessibilityInfo.isReduceMotionEnabled())
      .then(
        (enabled) => {
          if (!receivedChange) update(enabled);
        },
        () => {},
      );
    return () => {
      active = false;
      subscription?.remove();
    };
  }, []);

  return reduceMotion;
}
