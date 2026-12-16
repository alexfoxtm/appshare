/**
 * The two hooks behind the immersive Mirror: the status bar option and the
 * inset hold that keeps its hide from moving the layout.
 */

import { useNavigation } from "@react-navigation/native";
import { useLayoutEffect, useState } from "react";
import { Platform } from "react-native";

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import {
  heldMirrorInsets,
  heldMirrorMetrics,
  observeInsetHold,
  type MirrorInsetEdges,
  type MirrorInsetHold,
} from "./mirrorImmersive.ts";

/**
 * Hides the phone's status bar while a live picture owns the focused Mirror
 * screen, and gives it back when the share ends, the app leaves the foreground
 * or the route leaves.
 *
 * iOS only for now. Android's hide goes through the activity window, and the
 * Mirror surface and window focus must survive that on a device before it is
 * enabled there (see this lane's receipt).
 */
export function useMirrorImmersiveStatusBar(hidden: boolean): void {
  const navigation = useNavigation();
  const ios = Platform.OS === "ios";
  const applied = ios && hidden;
  useLayoutEffect(() => {
    if (!ios) return;
    navigation.setOptions({ statusBarHidden: applied });
  }, [applied, ios, navigation]);
}

/**
 * The insets and native metrics to lay out with: while the status bar is
 * hidden, the room it had in this window geometry is kept (the rules in
 * mirrorImmersive.ts), so the picture, the toolbar and the Duo rail never move
 * because of the hide. The options of a popped screen die with it, so nothing
 * has to be restored on unmount.
 */
export function useMirrorInsetHold(input: {
  readonly geometry: string;
  readonly insets: MirrorInsetEdges;
  readonly metrics: NativeLayoutMetrics | null;
}): {
  readonly insets: MirrorInsetEdges;
  readonly metrics: NativeLayoutMetrics | null;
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
    insets: heldMirrorInsets(current, input.insets),
    metrics: heldMirrorMetrics(current, input.metrics),
  };
}
