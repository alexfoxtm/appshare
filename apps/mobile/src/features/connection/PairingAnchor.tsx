import { requireNativeView, requireOptionalNativeModule } from "expo";
import type { ComponentType, Ref } from "react";
import { Platform, type ViewProps } from "react-native";

/** Fabric tags are positive int32 values; the native presenter admits nothing else. */
const MAX_FABRIC_TAG = 2 ** 31 - 1;

/**
 * Whether a value from `findNodeHandle` is an exact Fabric tag. Booleans,
 * floats, strings, zero and negatives are never sent to the native screen.
 */
export function isPairingAnchorTag(value: unknown): value is number {
  return (
    typeof value === "number" && Number.isInteger(value) && value > 0 && value <= MAX_FABRIC_TAG
  );
}

export type PairingAnchorProps = ViewProps & { readonly ref?: Ref<unknown> };

let mountCounter = 0;
const sessionPrefix = Date.now().toString(36);

/**
 * A non-secret token that is unique per anchor mount in this runtime and is
 * never reused. It is the view's `testID`, so the native admission can compare
 * the token of the view a Fabric tag resolves to with the token the caller
 * named, and a recycled tag can never stand in for another mount.
 */
export function newMountToken(): string {
  mountCounter += 1;
  return `pairing-anchor-${sessionPrefix}-${mountCounter}`;
}

interface ExpoGlobalWithViewConfig {
  readonly expo?: {
    getViewConfig?: (moduleName: string, viewName?: string) => unknown;
  };
}

/**
 * Whether Expo registered the named anchor view. The module's `ViewPrototypes`
 * is not a presence check: it only lists views that export functions, and the
 * anchor exports none. The runtime's view registry answers for a real view.
 */
function hasPairingAnchorView(): boolean {
  try {
    return (
      (globalThis as typeof globalThis & ExpoGlobalWithViewConfig).expo?.getViewConfig?.(
        "AppShareNetwork",
        "PairingAnchor",
      ) != null
    );
  } catch {
    return false;
  }
}

/**
 * Resolves the empty native anchor the pairing presenter takes its window,
 * Fabric tag and mount token from. It holds no input, shows nothing and starts
 * nothing. A missing module, or a partial one without the named view, stays
 * inert instead of throwing at import or failing at render.
 */
function resolvePairingAnchor(): ComponentType<PairingAnchorProps> | null {
  if (Platform.OS !== "ios" && Platform.OS !== "android") return null;
  try {
    // Look the module up first: a build without it must not throw at import time.
    const nativePairingModule = requireOptionalNativeModule("AppShareNetwork");
    if (nativePairingModule === null) return null;
    // iOS has always registered the view together with the module. Android can
    // link the module while the anchor view is absent, so require it there.
    if (Platform.OS === "android" && !hasPairingAnchorView()) return null;
    return requireNativeView<PairingAnchorProps>("AppShareNetwork", "PairingAnchor");
  } catch {
    return null;
  }
}

export const PairingAnchor = resolvePairingAnchor();
