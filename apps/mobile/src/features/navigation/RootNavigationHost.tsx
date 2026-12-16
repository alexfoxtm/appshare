import { useNavigation, type NavigationProp } from "@react-navigation/native";
import { useState, type ReactNode } from "react";
import { Platform } from "react-native";

import type { RootStackParamList } from "../../Stack";
import { home } from "../../connection/homePairing";
import type { ConnectionsTab } from "../connection/DeviceNavigation";
import { AndroidNavigationSurface } from "./AndroidNavigationSurface";
import { HomeTabsProvider } from "./HomeTabsContext";
import {
  activeRootDestinationId,
  canComposeOnRoute,
  isHomeTabDestination,
  shouldShowRootNavigation,
  type RootNavigationDestinationId,
} from "./navigationDestinations";
import { openConnections, openSettings } from "./rootNavigationActions";
import { useTopRouteName } from "./useTopRouteName";

/**
 * The shared navigation surface around the root stack. Android swaps between
 * the One UI floating pill and the Material bar/rail; every other platform and
 * the full-screen Mirror and Terminal routes keep the stack exactly as it was.
 */
export function RootNavigationHost(props: { readonly children: ReactNode }) {
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const routeName = useTopRouteName();
  const [homeTab, setHomeTab] = useState<ConnectionsTab>("devices");
  const activeId = activeRootDestinationId(routeName, homeTab);
  const visible = Platform.OS === "android" && shouldShowRootNavigation(routeName);

  const select = (id: RootNavigationDestinationId) => {
    if (!isHomeTabDestination(id)) {
      openSettings(navigation);
      return;
    }
    setHomeTab(id);
    if (routeName !== "Connections") openConnections(navigation);
  };

  // Compose pairs a Mac: Connections owns the pairing sheet and opens it for
  // the request, whether it was already on screen or the tap brought it back.
  const compose = () => openConnections(navigation, { compose: Date.now() });

  return (
    <HomeTabsProvider tab={homeTab} setTab={setHomeTab}>
      <AndroidNavigationSurface
        visible={visible}
        activeId={activeId}
        canCompose={home.isHomePairingAvailable() && canComposeOnRoute(routeName)}
        onCompose={compose}
        onSelect={select}
      >
        {props.children}
      </AndroidNavigationSurface>
    </HomeTabsProvider>
  );
}
