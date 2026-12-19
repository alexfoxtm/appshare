import { msg, useMessages } from "gt-react-native";
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { AccessibilityInfo } from "react-native";

import {
  isMirrorError,
  type AppShareMirrorViewHandle,
  type Viewport,
} from "../../../modules/appshare-mirror/src/index.ts";
import { m, type MessageResolver } from "../../i18n/messages";
import { describeMirrorError } from "./mirrorCopy";
import type { MirrorRouteInactive } from "./mirrorPresence.ts";
import { useReduceMotion, zoomAnimated } from "./mirrorReduceMotion.ts";
import { sameToken } from "./popoverDismiss.ts";
import {
  autoStartMode,
  chooseZoomSwitchMode,
  initialZoomSwitchState,
  readZoomSwitch,
  rememberedZoomCommand,
  type MirrorZoomMode,
} from "./mirrorZoomMode.ts";
import type { MirrorActionToken } from "./useMirrorSession";

type Mount = { view: AppShareMirrorViewHandle; token: MirrorActionToken };

/**
 * How long a pane must stay unchanged before a display-change re-choice reads it. A rotation
 * or fold reports several panes while the view moves; the last one is the destination.
 */
export const MIRROR_RECHOICE_SETTLE_MS = 200;

/** The same pane, within layout rounding. */
function samePane(a: Viewport["pane"], b: Viewport["pane"]): boolean {
  return Math.abs(a.width - b.width) <= 0.5 && Math.abs(a.height - b.height) <= 0.5;
}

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
  galaxy,
  initialMode,
  keepMode = false,
  onModeChange,
  captureToken,
  isRouteActive,
  subscribeToRouteInactive,
  setNotice,
  rememberedMode,
  onRememberMode,
}: {
  macId: string;
  owner: string | undefined;
  generation: number;
  busy: boolean;
  windowShare: boolean;
  /** The window's size class and fold: a change picks Fit or Fill again for the new pane. */
  display: string;
  /** The Galaxy view: its start rule allows a side-only crop to fill. */
  galaxy?: boolean;
  /** The mode a recreated screen had, restored once the new view settles. */
  initialMode?: MirrorZoomMode;
  /** Keep the mode across a display change instead of picking Fit or Fill again (Android). */
  keepMode?: boolean;
  /** The settled mode, so the screen can keep it across a recreation. */
  onModeChange?: (mode: MirrorZoomMode) => void;
  captureToken: () => MirrorActionToken;
  isRouteActive: () => boolean;
  subscribeToRouteInactive: (retire: (reason: MirrorRouteInactive) => void) => () => void;
  setNotice: (message: string) => void;
  /** This Mac's saved Fit or Fill, applied once to the first settled viewport. */
  rememberedMode?: MirrorZoomMode;
  /** Keep a Fit or Fill the person chose. */
  onRememberMode?: (mode: MirrorZoomMode) => void;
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
  const [zoomSwitch, setZoomSwitch] = useState(() =>
    initialMode === undefined
      ? initialZoomSwitchState
      : chooseZoomSwitchMode(initialZoomSwitchState, initialMode),
  );
  /** The remembered mode is applied once per native view: a new view is a new share. */
  const restored = useRef(false);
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
  /**
   * A mode the recreated view has not drawn yet: the screen's saved choice,
   * applied once the new viewport settles.
   */
  const restore = useRef<MirrorZoomMode | null>(initialMode ?? null);
  /**
   * A display change waiting for its pane to stop changing. Every report past the old pane
   * replaces the candidate and re-arms the quiet period, so an in-between pane of a rotation
   * or fold can never be the one the choice reads.
   */
  const restart = useRef<{
    display: string;
    from: Viewport["pane"] | null;
    pending: boolean;
    /** The newest viewport at a pane that differs from the one before the change. */
    viewport: Viewport | null;
    /** The quiet period after the last pane report. */
    timer: ReturnType<typeof setTimeout> | null;
    /** The mode before the change; the Galaxy keeps it instead of picking again. */
    mode: MirrorZoomMode;
  }>({ display, from: null, pending: false, viewport: null, timer: null, mode: zoomSwitch.mode });

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the native pane resizes after this commit; the restart waits for its viewport
  useLayoutEffect(() => {
    const due = restart.current;
    if (due.display === display) return;
    if (due.timer !== null) clearTimeout(due.timer);
    restart.current = {
      display,
      from: latest.current?.pane ?? null,
      pending: true,
      viewport: null,
      timer: null,
      // Captured before the moving panes can flip the switch's reading.
      mode: zoomSwitch.mode,
    };
  }, [display, zoomSwitch.mode]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the settle timer belongs to this hook's lifetime
  useEffect(
    () => () => {
      if (restart.current.timer !== null) clearTimeout(restart.current.timer);
    },
    [],
  );

  const ref = useCallback(
    (view: AppShareMirrorViewHandle | null) => {
      const next = view && { view, token: captureToken() };
      live.current = next;
      latest.current = null;
      setSettledScale(1);
      setMount(next);
      setViewport(null);
      // A new native view is a new base: nothing is held from the old one.
      // The Galaxy keeps the mode (its report settles it); iOS starts over.
      setZoomSwitch((state) => (keepMode ? { ...state, held: false } : initialZoomSwitchState));
      // This Mac's remembered mode applies to the new view again.
      restored.current = false;
    },
    [captureToken, keepMode],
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

  /** Applies the pending re-choice to the pane that stopped changing. */
  const applyRestart = useRef<() => void>(() => {});

  function record(next: Viewport) {
    if (!current()) return;
    if (next.picture.width > 0 && next.picture.height > 0) lastPicture.current = next.picture;
    if (next.pictureReady && next.gesture === "idle") setSettledScale(next.zoom);
    // While a kept mode waits for its new pane, a moving viewport cannot flip
    // the switch: the restart applies the mode that was chosen.
    if (!(keepMode && restart.current.pending)) {
      setZoomSwitch((state) => readZoomSwitch(state, next));
    }
    if (!next.pictureReady || next.gesture !== "idle") {
      request.current++;
      if (latest.current !== null) {
        latest.current = null;
        setViewport(null);
      }
      return;
    }
    const due = restart.current;
    // Re-arm on every settled report, even one at the old pane: a fold's
    // first reports are the old pane, and the quiet one is the destination.
    // Only the Galaxy keeps its mode, so only it needs to end a re-choice
    // whose pane never moved.
    if (due.pending && !busy && (keepMode || due.from === null || !samePane(due.from, next.pane))) {
      due.viewport = next;
      if (due.timer !== null) clearTimeout(due.timer);
      due.timer = setTimeout(() => {
        due.timer = null;
        // A newer display change or a finished choice owns the restart now.
        if (restart.current !== due || !due.pending) return;
        applyRestart.current();
      }, MIRROR_RECHOICE_SETTLE_MS);
    }
    // A kept mode is drawn again on the new pane; the native command resolves
    // the cover from that pane, never from a scale read on the old one.
    const wanted = restore.current;
    if (wanted !== null && !busy && next.pictureReady && next.gesture === "idle") {
      restore.current = null;
      if (wanted === "fill" ? !next.isCover : !next.isFit) void startAgain(wanted);
    }
    const previous = latest.current;
    const unchanged =
      previous?.zoom === next.zoom &&
      previous.maxZoom === next.maxZoom &&
      previous.fitAvailable === next.fitAvailable &&
      previous.isFit === next.isFit;
    if (!unchanged) {
      latest.current = next;
      setViewport(next);
    }
    applyRemembered(next);
  }

  /**
   * Starts this Mac's remembered Fit or Fill once, from a settled viewport. The native
   * command resolves the mode against the current pane, so a restored Fill is the live
   * cover, never the scale of an earlier share.
   */
  function applyRemembered(next: Viewport) {
    if (restored.current || busy || rememberedMode === undefined) return;
    if (!next.pictureReady || next.gesture !== "idle") return;
    restored.current = true;
    const command = rememberedZoomCommand(rememberedMode, next, windowShare);
    if (command !== null) void startAgain(command);
  }

  async function startAgain(mode: MirrorZoomMode) {
    if (!mount || busy) return;
    const id = ++request.current;
    try {
      // No animation: this runs while a resize is still settling, and the next layout would
      // cancel an animation short of its target. The choice must land whole.
      const after =
        mode === "fit"
          ? await mount.view.fit({ animated: false })
          : await mount.view.fill({ animated: false });
      if (id !== request.current || !current()) return;
      record(after);
      setZoomSwitch((state) => chooseZoomSwitchMode(state, mode));
    } catch {
      // Nobody pressed anything: a share that ended meanwhile needs no notice.
    }
  }

  // The settle timer runs after this commit, so it reads this render's guards and commands.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the timer is outside React; this keeps its callback on the latest render
  useLayoutEffect(() => {
    applyRestart.current = () => {
      const due = restart.current;
      const settled = due.viewport;
      if (!due.pending || busy || settled === null || !current()) return;
      due.pending = false;
      due.viewport = null;
      // The pane never changed: the kept mode already fits it, and the switch
      // must read viewports again instead of waiting for a pane that never comes.
      if (keepMode && due.from !== null && samePane(due.from, settled.pane)) return;
      // The Galaxy keeps the person's Fit or Fill across a fold; elsewhere
      // the start rule reads the new pane again.
      const mode = keepMode ? due.mode : autoStartMode(settled, windowShare, galaxy);
      if (mode === "fit" ? !settled.isFit : !settled.isCover) void startAgain(mode);
      else setZoomSwitch((state) => chooseZoomSwitchMode(state, mode));
    };
  });

  // The remembered mode can arrive after the first viewport (a preferences load) or have to
  // wait for a busy session: retry from the last settled one on every render.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the native Mirror view and the session are outside React; this keeps their settled viewport on the remembered mode
  useLayoutEffect(() => {
    if (latest.current !== null) applyRemembered(latest.current);
  });

  // One report per settled mode, so a recreated screen can keep it.
  const modeChanged = useRef(onModeChange);
  modeChanged.current = onModeChange;
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the mode is this hook's state; the screen keeps it outside React
  useEffect(() => {
    modeChanged.current?.(zoomSwitch.mode);
  }, [zoomSwitch.mode]);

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
      // Fit and Fill are the switch's own base choices: the answer decides it,
      // and this Mac keeps the person's pick for the next share.
      if (action === "fit" || action === "fill") {
        setZoomSwitch((state) => chooseZoomSwitchMode(state, action));
        onRememberMode?.(action);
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
  /**
   * The Flex control surface's samples: the one mounted view keeps the
   * pointer, the grant and the button bookkeeping, so the surface only hands
   * it the stroke. A build without the bridge stays inert.
   */
  const trackpadEvent = useCallback(
    (
      phase: "begin" | "move" | "end" | "cancel",
      time: number,
      width: number,
      x: number,
      y: number,
    ) => {
      const view = live.current?.view;
      if (view == null || typeof view.trackpadEvent !== "function") return;
      void view.trackpadEvent(phase, time, width, x, y).catch(() => {});
    },
    [],
  );
  return {
    key: JSON.stringify([macId, owner, generation, focus]),
    mounted: owned,
    ref,
    // The native picture size, for the controls rail's letterbox bands.
    picture: lastPicture.current,
    /** The shown part of the picture; a crop means the rest is reachable by panning. */
    visible: viewport?.visible ?? null,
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
    trackpadEvent,
  };
}
