/**
 * The floating controls follow the keyboard's own animation.
 *
 * `useKeyboardState` reports settled heights only: it jumps to the target at
 * willShow and drops after didHide, so a capsule driven by it leads the
 * keyboard up and lags it down. This animates the same lift with each event's
 * own duration and settles on the did events, so the chrome moves with the
 * keyboard instead of against it. The layout keeps using the settled height;
 * this only offsets the drawn container.
 */

import { useEffect, useRef } from "react";
import { Animated, Easing } from "react-native";
import { KeyboardController, KeyboardEvents } from "react-native-keyboard-controller";

/**
 * The container offset for a keyboard state: up by the part of the keyboard
 * that is not already the safe-area inset, else zero. The capsule already
 * sits above the home indicator, so lifting by the full keyboard height would
 * overshoot it by that inset.
 */
export function keyboardLiftFor(visible: boolean, height: number, safeBottom = 0): number {
  return visible ? -Math.max(0, height - Math.max(0, safeBottom)) : 0;
}

export function useMirrorKeyboardLift(safeBottom = 0) {
  const safeBottomRef = useRef(safeBottom);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- event handlers outlive this render
  useEffect(() => {
    safeBottomRef.current = safeBottom;
  }, [safeBottom]);
  const lift = useRef(
    new Animated.Value(
      keyboardLiftFor(
        KeyboardController.isVisible(),
        KeyboardController.state().height,
        safeBottom,
      ),
    ),
  ).current;

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the system keyboard animation
  useEffect(() => {
    const animate = (toValue: number, duration: number | undefined) => {
      lift.stopAnimation();
      Animated.timing(lift, {
        toValue,
        // The system reports the real duration; zero is an instant change and
        // must stay instant.
        duration: duration ?? 250,
        easing: Easing.bezier(0.25, 0.1, 0.25, 1),
        useNativeDriver: true,
      }).start();
    };
    const subscriptions = [
      KeyboardEvents.addListener("keyboardWillShow", ({ height, duration }) =>
        animate(keyboardLiftFor(true, height, safeBottomRef.current), duration),
      ),
      KeyboardEvents.addListener("keyboardWillHide", ({ duration }) =>
        animate(keyboardLiftFor(false, 0), duration),
      ),
      // The did events are the fallback when no will event is available (older
      // Android paths): settle exactly instead of leaving a half animation.
      KeyboardEvents.addListener("keyboardDidShow", ({ height }) => {
        lift.setValue(keyboardLiftFor(true, height, safeBottomRef.current));
      }),
      KeyboardEvents.addListener("keyboardDidHide", () => {
        lift.setValue(keyboardLiftFor(false, 0));
      }),
    ];
    return () => {
      // A resize that unmounts the stage must not keep animating a dead value.
      lift.stopAnimation();
      subscriptions.forEach((subscription) => subscription.remove());
    };
  }, [lift]);

  return lift;
}
