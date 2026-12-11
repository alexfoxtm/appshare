import { requireNativeView } from "expo";
import type { NativeSyntheticEvent, ViewProps } from "react-native";

import type { Hinge, HingeOrientation } from "./AndroidHingeObserver";

/** One `onHingeChange` payload: dp geometry in view space plus the window-space origin. */
export interface NativeHinge {
  readonly orientation?: HingeOrientation;
  readonly x?: number;
  readonly y?: number;
  readonly windowX?: number;
  readonly windowY?: number;
  readonly width?: number;
  readonly height?: number;
}

interface ObserverProps extends ViewProps {
  readonly onHingeChange: (event: NativeSyntheticEvent<NativeHinge>) => void;
}

const Observer = requireNativeView<ObserverProps>("T3FoldPosture");

/**
 * The callback adaptation: one native payload becomes the view-space hinge and, when the
 * window-space axes are present, the window-space hinge. Both rectangles keep the orientation
 * and only differ in their origin. A clear payload (`{}`) maps both to null.
 */
export function hingeFromNativeEvent(event: NativeHinge): {
  readonly hinge: Hinge | null;
  readonly windowHinge: Hinge | null;
} {
  const { orientation, x, y, width, height, windowX, windowY } = event;
  if (
    orientation === undefined ||
    x === undefined ||
    y === undefined ||
    width === undefined ||
    height === undefined
  ) {
    return { hinge: null, windowHinge: null };
  }
  const hinge = { orientation, x, y, width, height };
  return {
    hinge,
    windowHinge:
      windowX === undefined || windowY === undefined ? null : { ...hinge, x: windowX, y: windowY },
  };
}

/**
 * Reports a fold crease in this view's coordinates while the device is bent,
 * either like a book (vertical hinge) or like a tabletop/laptop (horizontal hinge).
 */
export function AndroidHingeObserver(props: {
  /** Receives the hinge in this view's coordinates and in window coordinates. */
  readonly onChange: (hinge: Hinge | null, windowHinge: Hinge | null) => void;
}) {
  return (
    <Observer
      pointerEvents="none"
      onHingeChange={({ nativeEvent }) => {
        const { hinge, windowHinge } = hingeFromNativeEvent(nativeEvent);
        props.onChange(hinge, windowHinge);
      }}
      style={{ position: "absolute", top: 0, bottom: 0, left: 0, right: 0 }}
    />
  );
}
