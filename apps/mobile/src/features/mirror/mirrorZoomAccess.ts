import { msg, useMessages } from "gt-react-native";
import { useCallback, useLayoutEffect, useMemo, useRef, useState } from "react";
import { AccessibilityInfo } from "react-native";

import {
  isMirrorError,
  type AppShareMirrorViewHandle,
  type Viewport,
} from "../../../modules/appshare-mirror/src/index.ts";
import { m, type MessageResolver } from "../../i18n/messages";
import { describeMirrorError } from "./mirrorCopy";
import { useReduceMotion, zoomAnimated } from "./mirrorReduceMotion.ts";
import { sameToken } from "./popoverDismiss.ts";
import {
  autoStartMode,
  chooseZoomSwitchMode,
  initialZoomSwitchState,
  readZoomSwitch,
  type MirrorZoomMode,
} from "./mirrorZoomMode.ts";
import type { MirrorActionToken } from "./useMirrorSession";

type Mount = { view: AppShareMirrorViewHandle; token: MirrorActionToken };

function zoomValue(viewport: Viewport, resolve: MessageResolver) {
  if (viewport.isFit) return resolve(msg("Fit"));
  const percent = Math.round(viewport.zoom * 100);
  return viewport.zoom >= viewport.maxZoom
    ? resolve(msg`Maximum zoom, ${{ percent }}%`)
    : resolve(msg`${{ percent }}%`);
}

function zoomResult(before: Viewport, after: Viewport, action: string) {
  if (after.zoom !== before.zoom) return zoomValue(after, m);
  if (action === "zoomOut" && after.isFit) return m(msg("Already fit"));
  if (action === "zoomIn" && after.zoom >= after.maxZoom) {
    return m(msg("Already at maximum zoom"));
  }
  // A native stroke can block the command before its first event reaches JS.
  return undefined;
}

export function useMirrorZoomAccess({
  macId,
  owner,
  generation,
  busy,
  windowShare,
  display,
  captureToken,
  isRouteActive,
  subscribeToRouteInactive,
  setNotice,
}: {
  macId: string;
  owner: string | undefined;
  generation: number;
  busy: boolean;
  windowShare: boolean;
  /** The window's size class and fold: a change picks Fit or Fill again for the new pane. */
  display: string;
  captureToken: () => MirrorActionToken;
  isRouteActive: () => boolean;
  subscribeToRouteInactive: (retire: () => void) => () => void;
  setNotice: (message: string) => void;
}) {
  const resolve = useMessages();
  const reduceMotion = useReduceMotion();
  /** An unknown preference stays still: only a known "off" animates. */
  const animated = zoomAnimated(reduceMotion);
  const [focus, setFocus] = useState(0);
  const [mount, setMount] = useState<Mount | null>(null);
  const live = useRef<Mount | null>(null);
  const [viewport, setViewport] = useState<Viewport | null>(null);
  /** Last settled switch choice: a transient null viewport must not flicker it. */
  const [zoomSwitch, setZoomSwitch] = useState(initialZoomSwitchState);
  const latest = useRef<Viewport | null>(null);
  /**
   * Last settled magnification. A pinch reports frames while `viewport` is
   * held null, so the chip keeps this factor through the gesture and only the
   * settle re-renders it: no per-frame state, no flicker.
   */
  const [settledScale, setSettledScale] = useState(1);
  /** The last reported picture size; a transient null during a gesture must not erase the letterbox geometry. */
  const lastPicture = useRef<{ width: number; height: number } | null>(null);
  const request = useRef(0);
  const controls = useMemo(() => ({ busy }), [busy]);
  const enabled = useRef(controls);
  /** A display change waiting for the first settled viewport whose pane is not `from`. */
  const restart = useRef<{ display: string; from: Viewport["pane"] | null; pending: boolean }>({
    display,
    from: null,
    pending: false,
  });

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the native pane resizes after this commit; the restart waits for its viewport
  useLayoutEffect(() => {
    if (restart.current.display === display) return;
    restart.current = { display, from: latest.current?.pane ?? null, pending: true };
  }, [display]);

  const ref = useCallback(
    (view: AppShareMirrorViewHandle | null) => {
      const next = view && { view, token: captureToken() };
      live.current = next;
      latest.current = null;
      setSettledScale(1);
      setMount(next);
      setViewport(null);
      // A new native view is a new base: nothing is held from the old one.
      setZoomSwitch(initialZoomSwitchState);
    },
    [captureToken],
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- even a batched blur and refocus must replace the native view
  useLayoutEffect(
    () =>
      subscribeToRouteInactive(() => {
        ref(null);
        setFocus((generation) => generation + 1);
      }),
    [ref, subscribeToRouteInactive],
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- already queued actions and promises must see the committed busy state
  useLayoutEffect(() => {
    enabled.current = controls;
  }, [controls]);

  const owned =
    mount !== null &&
    owner !== undefined &&
    mount.token.owner === owner &&
    mount.token.gen === generation &&
    mount.token.macId === macId;
  const current = () =>
    owned && live.current === mount && isRouteActive() && sameToken(mount.token, captureToken());

  function record(next: Viewport) {
    if (!current()) return;
    if (next.picture.width > 0 && next.picture.height > 0) lastPicture.current = next.picture;
    if (next.pictureReady && next.gesture === "idle") setSettledScale(next.zoom);
    setZoomSwitch((state) => readZoomSwitch(state, next));
    if (!next.pictureReady || next.gesture !== "idle") {
      request.current++;
      if (latest.current !== null) {
        latest.current = null;
        setViewport(null);
      }
      return;
    }
    const due = restart.current;
    if (
      due.pending &&
      !busy &&
      (due.from === null ||
        due.from.width !== next.pane.width ||
        due.from.height !== next.pane.height)
    ) {
      due.pending = false;
      const mode = autoStartMode(next, windowShare);
      if (mode === "fit" ? !next.isFit : !next.isCover) void startAgain(mode);
    }
    const previous = latest.current;
    if (
      previous?.zoom === next.zoom &&
      previous.maxZoom === next.maxZoom &&
      previous.fitAvailable === next.fitAvailable &&
      previous.isFit === next.isFit
    ) {
      return;
    }
    latest.current = next;
    setViewport(next);
  }

  async function startAgain(mode: MirrorZoomMode) {
    if (!mount || busy) return;
    const id = ++request.current;
    try {
      const after = mode === "fit" ? await mount.view.fit() : await mount.view.fill();
      if (id !== request.current || !current()) return;
      record(after);
      setZoomSwitch((state) => chooseZoomSwitchMode(state, mode));
    } catch {
      // Nobody pressed anything: a share that ended meanwhile needs no notice.
    }
  }

  async function run(action: string) {
    const before = latest.current;
    if (
      !mount ||
      !current() ||
      busy ||
      enabled.current !== controls ||
      !before ||
      before !== viewport
    )
      return;
    if (action === "fit" && !before.fitAvailable) return;
    if (action !== "fill" && action !== "fit" && action !== "zoomIn" && action !== "zoomOut")
      return;
    const id = ++request.current;
    const pending = () => id === request.current && current() && enabled.current === controls;
    try {
      // Fill carries no geometry: the native view resolves the cover from its
      // committed pane and picture when the command runs, so a resize between
      // this event and this press can never apply an obsolete ratio.
      const after =
        action === "fit"
          ? await mount.view.fit({ animated })
          : action === "fill"
            ? await mount.view.fill({ animated })
            : await mount.view.zoomBy(action === "zoomIn" ? 2 : 0.5, { animated });
      if (!pending()) return;
      if (!after.pictureReady || after.gesture !== "idle") {
        record(after);
        return;
      }
      if (
        latest.current !== before &&
        (latest.current?.zoom !== after.zoom || latest.current.maxZoom !== after.maxZoom)
      ) {
        return;
      }
      record(after);
      // Fit and Fill are the switch's own base choices: the answer decides it.
      if (action === "fit" || action === "fill") {
        setZoomSwitch((state) => chooseZoomSwitchMode(state, action));
      }
      const outcome = zoomResult(before, after, action);
      if (outcome) AccessibilityInfo.announceForAccessibility(outcome);
    } catch (error) {
      if (pending() && latest.current === before) {
        setNotice(describeMirrorError(isMirrorError(error) ? error.code : "unknown"));
      }
    }
  }

  const fitLabel = windowShare ? resolve(msg("Fit window")) : resolve(msg("Fit screen"));
  const available = owned && !busy && viewport !== null;
  const fitAvailable = available && viewport.fitAvailable;
  const fillAvailable = available && viewport.coverZoom > 1;
  return {
    key: JSON.stringify([macId, owner, generation, focus]),
    mounted: owned,
    ref,
    // The native picture size, for the controls rail's letterbox bands.
    // oxlint-disable-next-line react/refs -- the native picture size only labels the rail's letterbox bands, not render input
    picture: lastPicture.current,
    /** Current magnification; above 1 the picture covers the pane. */
    scale: viewport?.zoom ?? settledScale,
    available,
    fitAvailable,
    fitLabel,
    fitHint: resolve(msg("Shows the whole picture")),
    fillHint: resolve(msg("Fills the view with the picture")),
    mode: zoomSwitch.mode,
    value: available ? { text: zoomValue(viewport, resolve) } : undefined,
    fillAvailable,
    actions: available
      ? [
          { name: "zoomIn", label: resolve(msg("Zoom in")) },
          { name: "zoomOut", label: resolve(msg("Zoom out")) },
          ...(fitAvailable ? [{ name: "fit", label: fitLabel }] : []),
          ...(fillAvailable && zoomSwitch.mode !== "fill"
            ? [{ name: "fill", label: resolve(msg("Fill")) }]
            : []),
        ]
      : undefined,
    record,
    run,
  };
}
