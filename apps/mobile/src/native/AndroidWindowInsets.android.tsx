import { requireNativeView } from "expo";
import { useCallback, useState, type ReactNode } from "react";
import type { NativeSyntheticEvent, ViewProps } from "react-native";

import type {
  AndroidWindowInsetsReport,
  NativeWindowEdgeInsets,
  NativeWindowInsets,
} from "./AndroidWindowInsets";

interface ObserverProps extends ViewProps {
  readonly onInsetsChange: (event: NativeSyntheticEvent<NativeWindowInsets>) => void;
}

const Observer = requireNativeView<ObserverProps>("T3WindowInsets");

function sameEdges(a: NativeWindowEdgeInsets, b: NativeWindowEdgeInsets): boolean {
  return a.top === b.top && a.right === b.right && a.bottom === b.bottom && a.left === b.left;
}

/** Equal values keep the last object, so an unchanged report never re-renders. */
function sameInsets(a: NativeWindowInsets | null, b: NativeWindowInsets): boolean {
  return (
    a !== null &&
    sameEdges(a.systemBars, b.systemBars) &&
    sameEdges(a.displayCutout, b.displayCutout) &&
    sameEdges(a.ime, b.ime) &&
    a.imeVisible === b.imeVisible
  );
}

/**
 * The window's inset sources, split by the native view: the system bars, the
 * display cutout and the IME keep their own edges. The observer takes no
 * touches and fills the stage root, so every inset update reaches it.
 */
export function useAndroidWindowInsets(): AndroidWindowInsetsReport {
  const [insets, setInsets] = useState<NativeWindowInsets | null>(null);
  const onInsetsChange = useCallback(
    ({ nativeEvent }: NativeSyntheticEvent<NativeWindowInsets>) => {
      setInsets((current) => (sameInsets(current, nativeEvent) ? current : nativeEvent));
    },
    [],
  );
  const observer: ReactNode = (
    <Observer
      pointerEvents="none"
      onInsetsChange={onInsetsChange}
      style={{ position: "absolute", top: 0, right: 0, bottom: 0, left: 0 }}
    />
  );
  return { insets, observer };
}
