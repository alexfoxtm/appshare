import { requireNativeView } from "expo";
import type { NativeSyntheticEvent, ViewProps } from "react-native";

import type { Hinge, HingeOrientation } from "./AndroidHingeObserver";

interface NativeHinge {
  readonly orientation?: HingeOrientation;
  readonly x?: number;
  readonly y?: number;
  readonly windowX?: number;
  readonly width?: number;
  readonly height?: number;
}

interface ObserverProps extends ViewProps {
  readonly onHingeChange: (event: NativeSyntheticEvent<NativeHinge>) => void;
}

const Observer = requireNativeView<ObserverProps>("T3FoldPosture");

function toHinge(event: NativeHinge): Hinge | null {
  const { orientation, x, y, width, height } = event;
  if (
    orientation === undefined ||
    x === undefined ||
    y === undefined ||
    width === undefined ||
    height === undefined
  ) {
    return null;
  }
  return { orientation, x, y, width, height };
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
        const hinge = toHinge(nativeEvent);
        const windowX = nativeEvent.windowX;
        props.onChange(hinge, hinge && windowX !== undefined ? { ...hinge, x: windowX } : null);
      }}
      style={{ position: "absolute", top: 0, bottom: 0, left: 0, right: 0 }}
    />
  );
}
