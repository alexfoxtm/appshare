import type { NavigationState } from "@react-navigation/native";

import { resetRootStack, type RootStackNavigation } from "./root-stack-reset";

/** The root stack with only its first screen, Connections. */
export function androidWorkspaceNavigationState(state: NavigationState) {
  const home = state.routes.find((route) => route.name === "Connections") ?? {
    name: "Connections",
  };
  return { ...state, index: 0, routes: [home] };
}

export function resetAndroidWorkspace(navigation: RootStackNavigation) {
  resetRootStack(navigation, androidWorkspaceNavigationState);
}
