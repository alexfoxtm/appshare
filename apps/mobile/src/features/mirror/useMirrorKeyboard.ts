/**
 * The floating controls follow the keyboard's own animation, and the layout
 * reads the same accepted state.
 *
 * `useKeyboardState` reports settled heights only: it jumps to the target at
 * willShow and drops after didHide, so a capsule driven by it leads the
 * keyboard up and lags it down. This animates the same lift with each event's
 * own duration and settles on the did events, so the chrome moves with the
 * keyboard instead of against it. The layout keeps using the settled height;
 * this only offsets the drawn container. Both come from one event stream so a
 * discarded event cannot rebuild the layout behind the lift's back.
 */

import { useEffect, useRef, useState } from "react";
import { Animated, Easing } from "react-native";
import { KeyboardController, KeyboardEvents } from "react-native-keyboard-controller";

import {
  initialKeyboardTransitionState,
  reduceKeyboardTransition,
  type KeyboardLiftEvent,
  type KeyboardTransitionState,
} from "./mirrorKeyboardTransition";

/** The container offset for a keyboard state: up by its height, else zero. */
export function keyboardLiftFor(visible: boolean, height: number): number {
  return visible ? -Math.max(0, height) : 0;
}

export function useMirrorKeyboard() {
  const [height, setHeight] = useState(() =>
    KeyboardController.isVisible() ? Math.max(0, KeyboardController.state().height) : 0,
  );
  const lift = useRef(
    new Animated.Value(
      keyboardLiftFor(KeyboardController.isVisible(), KeyboardController.state().height),
    ),
  ).current;
  const transition = useRef<KeyboardTransitionState>(
    initialKeyboardTransitionState(
      KeyboardController.isVisible() ? KeyboardController.state().height : 0,
    ),
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the system keyboard animation
  useEffect(() => {
    const handle = (event: KeyboardLiftEvent) => {
      const result = reduceKeyboardTransition(transition.current, event);
      transition.current = result.state;
      const decision = result.decision;
      if (decision === null) return;
      if (decision.type === "animate") {
        lift.stopAnimation();
        Animated.timing(lift, {
          toValue: decision.toValue,
          // The system reports the real duration; zero is an instant change and
          // must stay instant.
          duration: decision.duration ?? 250,
          easing: Easing.bezier(0.25, 0.1, 0.25, 1),
          useNativeDriver: true,
        }).start();
      } else {
        lift.setValue(decision.toValue);
      }
      setHeight(result.state.height);
    };
    const subscriptions = [
      KeyboardEvents.addListener("keyboardWillShow", ({ height, duration }) =>
        handle({ type: "willShow", height, duration }),
      ),
      KeyboardEvents.addListener("keyboardWillHide", ({ duration }) =>
        handle({ type: "willHide", duration }),
      ),
      KeyboardEvents.addListener("keyboardDidShow", ({ height }) =>
        handle({ type: "didShow", height }),
      ),
      KeyboardEvents.addListener("keyboardDidHide", () => handle({ type: "didHide" })),
    ];
    return () => {
      // A resize that unmounts the stage must not keep animating a dead value.
      lift.stopAnimation();
      subscriptions.forEach((subscription) => subscription.remove());
    };
  }, [lift]);

  return { height, lift };
}
