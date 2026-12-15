import { useNavigation } from "@react-navigation/native";
import { useCallback, useSyncExternalStore } from "react";

interface NestedRouteState {
  readonly index?: number;
  readonly routes?: ReadonlyArray<{
    readonly name: string;
    readonly state?: NestedRouteState;
  }>;
}

/** The slice of the container ref the surface reads. */
interface TopRouteNavigation {
  readonly isReady?: () => boolean;
  readonly getState: () => NestedRouteState | undefined;
  /** The mounted navigator's state; the container's own state can stay unset. */
  readonly getRootState?: () => NestedRouteState | undefined;
  readonly addListener: (event: "state", listener: () => void) => () => void;
}

/** The focused route at the bottom of any nested navigator state. */
export function topRouteName(state: NestedRouteState | undefined): string | undefined {
  let current = state;
  while (current?.routes?.length) {
    const route = current.routes[current.index ?? current.routes.length - 1];
    if (!route) return undefined;
    if (!route.state?.routes?.length) return route.name;
    current = route.state;
  }
  return undefined;
}

/**
 * The route on top of the root stack, read through the container ref so the
 * surface can live beside the navigator instead of inside one of its screens.
 */
export function useTopRouteName(): string | undefined {
  const navigation = useNavigation<TopRouteNavigation>();
  const subscribe = useCallback(
    (onChange: () => void) => navigation.addListener("state", onChange),
    [navigation],
  );
  const getSnapshot = useCallback(() => {
    // The container ref is not attached during the first render; the first
    // state event lands after subscribing.
    if (navigation.isReady?.() === false) return undefined;
    // At the root the container's own state can stay unset even after the
    // navigator mounts, so prefer the navigator's state.
    return topRouteName(navigation.getRootState?.() ?? navigation.getState());
  }, [navigation]);
  return useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
}
