import { useLayoutEffect, useRef, useState } from "react";
import { Animated, Easing, View } from "react-native";

import type { MirrorGalaxyFold } from "./mirrorChrome.ts";
import { useReduceMotion, zoomAnimated } from "./mirrorReduceMotion.ts";

const FOLD_TRANSITION_MS = 240;
/** The re-placed stream and controls ease in from a dim frame, never from black. */
const FOLD_FADE_FROM = 0.3;

/** A View whose opacity follows the fold transition. */
export const FoldFadeView = Animated.createAnimatedComponent(View);

/**
 * Samsung asks for a visible transition into and out of Flex mode. When the Galaxy's fold
 * plan changes, this opacity eases from a dim frame to 1 once on the native driver; the stage
 * fades the stream and the controls in with it. Reduced motion, and the first render, stay at 1.
 */
export function useFoldTransition(posture: MirrorGalaxyFold["posture"] | null): Animated.Value {
  const reduceMotion = useReduceMotion();
  const [progress] = useState(() => new Animated.Value(1));
  const previous = useRef(posture);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- starts a native-driver animation before the new fold layout paints
  useLayoutEffect(() => {
    if (previous.current === posture) return;
    previous.current = posture;
    if (!zoomAnimated(reduceMotion)) return;
    progress.setValue(FOLD_FADE_FROM);
    const animation = Animated.timing(progress, {
      toValue: 1,
      duration: FOLD_TRANSITION_MS,
      easing: Easing.out(Easing.cubic),
      useNativeDriver: true,
    });
    animation.start();
    return () => {
      animation.stop();
      progress.setValue(1);
    };
  }, [posture, reduceMotion, progress]);
  return progress;
}
