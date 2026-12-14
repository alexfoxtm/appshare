/**
 * The picture slot's rectangle as UI-thread shared values: 220 ms cubic-out
 * on a layout change, snapped under Reduce Motion. Keyed on the four
 * primitives, so an equal rect starts nothing; a retarget cancels the timing
 * already in flight.
 */

import { useEffect } from "react";
import {
  Easing,
  useAnimatedStyle,
  useReducedMotion,
  useSharedValue,
  withTiming,
} from "react-native-reanimated";

import type { MirrorRect } from "./mirrorLayout.ts";

/** Long enough to read as motion, short enough to track a drag or a fold. */
const PICTURE_RECT_DURATION_MS = 220;
const pictureRectEasing = Easing.out(Easing.cubic);

export function useMirrorPictureRectAnimation(rect: MirrorRect) {
  const { x, y, width, height } = rect;
  const reduceMotion = useReducedMotion();
  const animatedX = useSharedValue(x);
  const animatedY = useSharedValue(y);
  const animatedWidth = useSharedValue(width);
  const animatedHeight = useSharedValue(height);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- shared values are the external animation state; each primitive change retargets them
  useEffect(() => {
    const config = reduceMotion
      ? { duration: 0 }
      : { duration: PICTURE_RECT_DURATION_MS, easing: pictureRectEasing };
    animatedX.value = withTiming(x, config);
    animatedY.value = withTiming(y, config);
    animatedWidth.value = withTiming(width, config);
    animatedHeight.value = withTiming(height, config);
  }, [x, y, width, height, reduceMotion, animatedX, animatedY, animatedWidth, animatedHeight]);

  return useAnimatedStyle(() => ({
    left: animatedX.value,
    top: animatedY.value,
    width: animatedWidth.value,
    height: animatedHeight.value,
  }));
}
