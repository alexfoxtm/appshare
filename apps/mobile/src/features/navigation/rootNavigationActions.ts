import type { NavigationProp } from "@react-navigation/native";

import type { RootStackParamList } from "../../Stack";

type RootNavigation = Pick<NavigationProp<RootStackParamList>, "dispatch" | "getState">;

/**
 * React Navigation 7's navigate pushes a second copy of a screen that is not
 * focused, so repeated tab taps would grow the stack and add an unexpected
 * Back step. Reuse a route that is already there with POP_TO, and only push
 * when it is absent.
 */
function openRootRoute(navigation: RootNavigation, name: string, params?: object) {
  const exists = navigation.getState()?.routes.some((route) => route.name === name) ?? false;
  navigation.dispatch(
    exists
      ? { type: "POP_TO", payload: { name, params } }
      : { type: "NAVIGATE", payload: { name, params } },
  );
}

export function openConnections(
  navigation: RootNavigation,
  params?: { readonly compose?: number },
) {
  openRootRoute(navigation, "Connections", params);
}

export function openSettings(navigation: RootNavigation) {
  openRootRoute(navigation, "SettingsAppearance");
}
