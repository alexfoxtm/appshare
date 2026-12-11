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

// Look the module up first: a build without it must not throw at import time.
const nativePairingModule = requireOptionalNativeModule("AppShareNetwork");

/**
 * The empty native anchor the Apple pairing presenter resolves its window and
 * responder chain from. It holds no input, shows nothing and starts nothing.
 * Android has no Apple pairing screen, so there is no anchor there.
 */
export const PairingAnchor: ComponentType<PairingAnchorProps> | null =
  Platform.OS === "ios" && nativePairingModule !== null
    ? requireNativeView<PairingAnchorProps>("AppShareNetwork", "PairingAnchor")
    : null;
