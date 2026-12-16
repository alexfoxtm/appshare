/**
 * One accepted keyboard state for the Mirror chrome: the settled layout
 * height and the Animated.Value the controls are drawn with, from one
 * KeyboardEvents subscription. The lift targets the keyboard height past the
 * safe-area inset; unmounting stops the animation.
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

/** The container offset for a keyboard state: up by its height past the safe area, else zero. */
export function keyboardLiftFor(visible: boolean, height: number, safeBottom = 0): number {
  return visible ? -Math.max(0, height - Math.max(0, safeBottom)) : 0;
}

export function useMirrorKeyboard(safeBottom = 0) {
  const safeBottomRef = useRef(safeBottom);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- event handlers outlive this render
  useEffect(() => {
    safeBottomRef.current = safeBottom;
  }, [safeBottom]);
  const [height, setHeight] = useState(() =>
    KeyboardController.isVisible() ? Math.max(0, KeyboardController.state().height) : 0,
  );
  /**
   * The height the chrome keeps reserved while the lift animates. An animated
   * decision only keeps or raises it (Math.max): a shorter show or a hide holds
   * the old lifted slot. Only a did settle lowers it, so a hide stays reserved
   * until its didHide and a shrink until its didShow.
   */
  const [reservedHeight, setReservedHeight] = useState(height);
  // oxlint-disable-next-line react/refs -- the Animated.Value is created once and driven by keyboard listeners, never written during render
  const lift = useRef(
    new Animated.Value(
      keyboardLiftFor(
        KeyboardController.isVisible(),
        KeyboardController.state().height,
        safeBottom,
      ),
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
      const toValue = keyboardLiftFor(decision.height > 0, decision.height, safeBottomRef.current);
      if (decision.type === "animate") {
        lift.stopAnimation();
        Animated.timing(lift, {
          toValue,
          // The system reports the real duration; zero is an instant change and
          // must stay instant.
          duration: decision.duration ?? 250,
          easing: Easing.bezier(0.25, 0.1, 0.25, 1),
          useNativeDriver: true,
        }).start();
      } else {
        lift.setValue(toValue);
      }
      setHeight(result.state.height);
      // An animated change never lowers the reservation: the painted lift is
      // still at the old offset (a shrink from 336 to 292 would otherwise draw
      // the rail over the picture for the animation's length). A show raises it
      // at once; the matching did event settles it exactly.
      setReservedHeight((current) =>
        decision.type === "settle" ? decision.height : Math.max(current, decision.height),
      );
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

  return { height, lift, reservedHeight };
}
