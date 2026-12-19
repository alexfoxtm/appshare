/**
 * The hooks behind the immersive Mirror: the iOS status bar option, the
 * Android system bars, and the inset hold that keeps their hide from moving
 * the layout.
 */

import { useNavigation } from "@react-navigation/native";
import { requireOptionalNativeModule } from "expo";
import { useLayoutEffect, useState } from "react";
import { AppState, Platform } from "react-native";

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import {
  heldMirrorInsets,
  heldMirrorMetrics,
  mirrorBarsAway,
  observeInsetHold,
  type MirrorInsetEdges,
  type MirrorInsetHold,
} from "./mirrorImmersive.ts";

/**
 * Hides the phone's status bar while a live picture owns the focused Mirror screen, and gives
 * it back when the share ends, the app leaves the foreground or the route leaves. iOS only:
 * Android hides both bars through the window instead, in useAndroidSystemBarsHidden.
 */
export function useMirrorImmersiveStatusBar(hidden: boolean): void {
  const navigation = useNavigation();
  const ios = Platform.OS === "ios";
  const applied = ios && hidden;
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the navigation options live outside React; the status bar follows the live picture
  useLayoutEffect(() => {
    if (!ios) return;
    navigation.setOptions({ statusBarHidden: applied });
  }, [applied, ios, navigation]);
}

/**
 * The Android window's bars, from the native module that also reports their
 * insets. Absent in a test or a native build older than the function.
 */
type SystemBarsController = {
  readonly setSystemBarsHidden?: (hidden: boolean) => void;
};

function systemBarsController(): SystemBarsController | null {
  if (Platform.OS !== "android") return null;
  const module = requireOptionalNativeModule<SystemBarsController>("T3WindowInsets");
  return module?.setSystemBarsHidden === undefined ? null : module;
}

/**
 * Hides both Android system bars while a live picture owns the screen. A swipe
 * from an edge still reveals them transiently. They come back on every leave:
 * a route change, the share ending, a sheet, and the app leaving the
 * foreground, so a background and return never finds them stuck hidden.
 */
export function useAndroidSystemBarsHidden(hidden: boolean): void {
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the window's system bars are an external surface the app does not own
  useLayoutEffect(() => {
    const controller = systemBarsController();
    if (controller === null) return;
    const apply = (appState: string | null | undefined) =>
      controller.setSystemBarsHidden?.(hidden && appState === "active");
    apply(AppState.currentState);
    const subscription = AppState.addEventListener("change", apply);
    return () => {
      subscription.remove();
      controller.setSystemBarsHidden?.(false);
    };
  }, [hidden]);
}

/**
 * The insets and native metrics to lay out with: while the system bars are hidden, the room
 * they had in this window geometry is kept (the rules in mirrorImmersive.ts), so the picture,
 * toolbar and vertical side bar never move because of the hide. The IME's own bottom edge
 * still passes. A popped screen's options die with it.
 */
export function useMirrorInsetHold(input: {
  readonly geometry: string;
  readonly insets: MirrorInsetEdges;
  readonly metrics: NativeLayoutMetrics | null;
  /** The same fact that hides the system bars: the extension follows it. */
  readonly barsHidden: boolean;
  /** The IME is lifting the bottom edge: its height is not bar room to hold. */
  readonly keyboardOwnsBottom: boolean;
}): {
  readonly insets: MirrorInsetEdges;
  readonly metrics: NativeLayoutMetrics | null;
  /** The bars are away, so Fill may use their bottom room. */
  readonly barsAway: boolean;
} {
  const [hold, setHold] = useState<MirrorInsetHold | null>(null);
  /* oxlint-disable react/set-state-in-effect -- the hold is the native layout's value, applied before paint */
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the native layout report is an external source for the held inset
  useLayoutEffect(() => {
    // Observe every render's input, but only ask for one when the hold really
    // moves: an equal-value set still costs a render before React bails.
    const next = observeInsetHold(hold, input);
    if (next !== hold) setHold(next);
  });
  /* oxlint-enable react/set-state-in-effect */
  const current = hold !== null && hold.geometry === input.geometry ? hold : null;
  return {
    insets: heldMirrorInsets(current, input.insets, input.keyboardOwnsBottom),
    metrics: heldMirrorMetrics(current, input.metrics),
    barsAway: mirrorBarsAway(current, input.insets),
  };
}
