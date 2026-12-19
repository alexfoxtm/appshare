import { useMemo, useSyncExternalStore } from "react";
import { StyleSheet, View, type NativeSyntheticEvent } from "react-native";

import type { TerminalSelection } from "../connection/terminalSelection";
import { TerminalSurface } from "./NativeTerminalSurface";
import { resolveHomeTerminal, type TerminalStatus } from "./homeTerminalView";
import type { TerminalTheme } from "./terminalTheme";

/** The route's content rect in window coordinates: the exact PTY viewport. */
export type HomeTerminalFrame = Readonly<{ x: number; y: number; width: number; height: number }>;

export type HomeTerminalHostState = Readonly<{
  selection: TerminalSelection;
  viewerActive: boolean;
  theme: TerminalTheme;
  fontSize: number;
  frame: HomeTerminalFrame;
  /**
   * The readable margin the renderer keeps on its leading edge, in points.
   * The wrapper already reserves the window's safe area; this is the text
   * margin inside it, applied by the native surface itself.
   */
  contentInsetLeft: number;
  /**
   * The readable margin the renderer keeps above its first row, in points.
   * Same rule as the leading inset: the native surface owns it, so the first
   * row is never clipped by the glass.
   */
  contentInsetTop: number;
  /**
   * The route's rect is empty or split off this pane, or the native grid's minimum complete
   * rows do not fit. The frame stays the last usable one so native is untouched, but its cells
   * are covered and input, IME and accessibility are suspended until a fresh measurement.
   */
  masked: boolean;
  onStatus: (event: NativeSyntheticEvent<TerminalStatus>) => void;
}>;

// The one native Home Terminal, kept as a sibling of the navigator so no route
// transition can detach it. The route still owns the session machine, the
// admission and the input queue; this host only renders the view it reports.
let hostState: HomeTerminalHostState | null = null;
const hostListeners = new Set<() => void>();

function publish(next: HomeTerminalHostState | null) {
  if (hostState === next) return;
  hostState = next;
  for (const listener of hostListeners) listener();
}

export function publishHomeTerminalHost(next: HomeTerminalHostState) {
  publish(next);
}

/** Clears the host only for the owner that still owns it. */
export function clearHomeTerminalHost(owner: string) {
  if (hostState?.selection.owner === owner) publish(null);
}

function subscribe(listener: () => void) {
  hostListeners.add(listener);
  return () => {
    hostListeners.delete(listener);
  };
}

function hostStateSnapshot() {
  return hostState;
}

/**
 * Renders below the navigator, at the rect the Terminal route measured. The
 * view never unmounts on a push or a blur: the route's overlays draw above it
 * and `viewerActive` gates native input, IME and accessibility.
 */
export function HomeTerminalHost() {
  // The snapshot is the state object itself: React Compiler treats a module
  // read as stable, so reading `hostState` directly would freeze the view.
  const current = useSyncExternalStore(subscribe, hostStateSnapshot);
  const bridge = useMemo(() => resolveHomeTerminal(), []);
  const NativeView = bridge?.View;
  if (current === null || NativeView === undefined) return null;
  const { frame } = current;
  return (
    // A hidden viewer takes no touches at all; a visible one lets them through
    // to the Terminal itself.
    <View
      pointerEvents={current.viewerActive ? "box-none" : "none"}
      style={StyleSheet.absoluteFill}
    >
      <View
        pointerEvents="box-none"
        accessibilityElementsHidden={current.masked}
        importantForAccessibility={current.masked ? "no-hide-descendants" : "auto"}
        style={{
          position: "absolute",
          left: frame.x,
          top: frame.y,
          width: frame.width,
          height: frame.height,
        }}
      >
        <TerminalSurface
          pairedView={NativeView}
          selection={current.selection}
          // The mask suspends the native editor too: its IME and hardware keys
          // reach the Mac without passing through the route. This gates input
          // only, so the owner, attachment and shell all stay.
          viewerActive={current.viewerActive && !current.masked}
          onStatus={current.onStatus}
          theme={current.theme}
          fontSize={current.fontSize}
          contentInsetLeft={current.contentInsetLeft}
          contentInsetTop={current.contentInsetTop}
          style={{ flex: 1 }}
        />
        {current.masked ? (
          // Opaque and touch-owning: a rect the route could not measure must
          // not show an older picture or send taps to an invisible cell.
          <View
            testID="terminal-mask"
            onStartShouldSetResponder={() => true}
            style={[StyleSheet.absoluteFill, { backgroundColor: current.theme.background }]}
          />
        ) : null}
      </View>
    </View>
  );
}
