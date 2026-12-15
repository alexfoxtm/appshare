export { PairingAnchor, isPairingAnchorTag } from "../../connection/homePairing";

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
