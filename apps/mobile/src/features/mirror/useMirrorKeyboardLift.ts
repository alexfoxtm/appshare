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

/** The container offset for a keyboard state: up by its height, else zero. */
export function keyboardLiftFor(visible: boolean, height: number): number {
  return visible ? -Math.max(0, height) : 0;
}

/** The last will event: what the lift is currently animating toward. */
export type KeyboardWillTarget = {
  readonly kind: "show" | "hide";
  /** Native emission time: the only ordering evidence the events carry. */
  readonly timestamp: number;
};

/**
 * Whether a didHide may settle the lift exactly.
 *
 * A did event is the fallback for platforms that send no will events (older
 * Android paths), so before any will event it always settles. Once a will
 * event is seen it is the current target: a didHide delivered for a superseded
 * hide while a newer show is running must not drop that show. Timestamps are
 * the native emission order, so a didHide emitted before the show still
 * settles; one emitted at or after it cannot.
 *
 * Residual ambiguity, kept deliberately: a platform that sends willShow but no
 * willHide would have its real didHide ignored. That path is unobserved, and
 * distinguishing it would need native generation evidence (see the README).
 */
export function settlesDidHide(
  lastWill: KeyboardWillTarget | null,
  didHideTimestamp: number,
): boolean {
  if (lastWill === null || lastWill.kind === "hide") return true;
  return didHideTimestamp < lastWill.timestamp;
}

export function useMirrorKeyboardLift() {
  const lift = useRef(
    new Animated.Value(
      keyboardLiftFor(KeyboardController.isVisible(), KeyboardController.state().height),
    ),
  ).current;

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows the system keyboard animation
  useEffect(() => {
    /** The latest will event; null until one arrives (did-only platforms). */
    let lastWill: KeyboardWillTarget | null = null;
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
      KeyboardEvents.addListener("keyboardWillShow", ({ height, duration, timestamp }) => {
        lastWill = { kind: "show", timestamp };
        animate(keyboardLiftFor(true, height), duration);
      }),
      KeyboardEvents.addListener("keyboardWillHide", ({ duration, timestamp }) => {
        lastWill = { kind: "hide", timestamp };
        animate(keyboardLiftFor(false, 0), duration);
      }),
      // The did events are the fallback when no will event is available (older
      // Android paths): settle exactly instead of leaving a half animation.
      KeyboardEvents.addListener("keyboardDidShow", ({ height }) => {
        lift.setValue(keyboardLiftFor(true, height));
      }),
      KeyboardEvents.addListener("keyboardDidHide", ({ timestamp }) => {
        // A didHide from a superseded hide must not settle the show running now.
        if (!settlesDidHide(lastWill, timestamp)) return;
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
