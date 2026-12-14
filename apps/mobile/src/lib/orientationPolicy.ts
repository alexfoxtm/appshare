/**
 * Mirror and HomeTerminal own rotation. Leaving an owner holds the grant
 * until the transition settles, so the window cannot rotate mid-animation.
 * Repeating an event for the same owner is a duplicate: it must not churn
 * the native snapshot revision.
 */

export const ROTATION_ROUTES = ["Mirror", "HomeTerminal"] as const;

export type RotationRoute = (typeof ROTATION_ROUTES)[number];

export function isRotationRoute(name: string | undefined): name is RotationRoute {
  return name !== undefined && (ROTATION_ROUTES as readonly string[]).includes(name);
}

export type OrientationState = {
  /** Route key of the owner granting rotation; "" when no owner holds it. */
  readonly heldKey: string;
  /** Revision of the last snapshot handed to the native owner. */
  readonly revision: number;
};

export type OrientationEvent = {
  /** Current top route; undefined before the navigator is ready. */
  readonly routeName?: string | undefined;
  readonly routeKey?: string | undefined;
  /** The transition finished or its gesture was cancelled. */
  readonly settled?: boolean | undefined;
};

/** The native owner reads `${revision}:${key}`; an empty key releases the grant. */
export type OrientationSnapshot = {
  readonly revision: number;
  readonly key: string;
};

export type OrientationResolution = {
  readonly state: OrientationState;
  /** Present only when the native owner must see a new revision. */
  readonly snapshot?: OrientationSnapshot;
};

export const INITIAL_ORIENTATION_STATE: OrientationState = { heldKey: "", revision: 0 };

/**
 * Owners grant immediately, even mid-transition. Any other route holds a live
 * grant until the transition settles; an unknown route is not evidence that
 * the owner was left, so it holds too.
 */
export function resolveOrientation(
  state: OrientationState,
  event: OrientationEvent,
): OrientationResolution {
  if (isRotationRoute(event.routeName)) {
    const heldKey = event.routeKey ?? "";
    if (heldKey === "" || heldKey === state.heldKey) return { state };
    const revision = state.revision + 1;
    return { state: { heldKey, revision }, snapshot: { revision, key: heldKey } };
  }

  if (event.routeName === undefined || state.heldKey === "" || event.settled !== true) {
    return { state };
  }

  const revision = state.revision + 1;
  return { state: { heldKey: "", revision }, snapshot: { revision, key: "" } };
}

export function encodeOrientationSnapshot(snapshot: OrientationSnapshot): string {
  return `${snapshot.revision}:${snapshot.key}`;
}
