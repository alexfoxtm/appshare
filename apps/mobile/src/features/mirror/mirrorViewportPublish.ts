/**
 * At most one Mirror viewport publish per window: pushes buffer the newest
 * value, the window's close publishes it, and `cancel` drops it for a gesture
 * clear, route retirement or unmount. React state stays the published value;
 * `mirrorZoomAccess` keeps its own `latest` ref immediate for commands.
 */

import { useEffect, useMemo } from "react";

import type { Viewport } from "../../../modules/appshare-mirror/src/index.ts";

/** One publish per window: a resize stream redraws at most ten times a second. */
export const MIRROR_VIEWPORT_PUBLISH_MS = 100;

export type ViewportPublisher = {
  /** Buffer the newest viewport; it publishes when the window closes. */
  push(viewport: Viewport): void;
  /** Drop the buffered viewport without publishing it. */
  cancel(): void;
};

export function createViewportPublisher(
  publish: (viewport: Viewport) => void,
  windowMs: number = MIRROR_VIEWPORT_PUBLISH_MS,
): ViewportPublisher {
  let timer: ReturnType<typeof setTimeout> | null = null;
  let pending: Viewport | null = null;
  return {
    push(viewport) {
      pending = viewport;
      timer ??= setTimeout(() => {
        timer = null;
        const next = pending;
        pending = null;
        if (next !== null) publish(next);
      }, windowMs);
    },
    cancel() {
      if (timer !== null) clearTimeout(timer);
      timer = null;
      pending = null;
    },
  };
}

/**
 * A publisher cancelled on unmount. `publish` must be stable (useCallback):
 * a new callback would open a new window on every render.
 */
export function useViewportPublisher(publish: (viewport: Viewport) => void): ViewportPublisher {
  const publisher = useMemo(() => createViewportPublisher(publish), [publish]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a pending window is a timer held until unmount
  useEffect(() => () => publisher.cancel(), [publisher]);
  return publisher;
}
