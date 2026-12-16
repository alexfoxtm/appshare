import { msg, type Msg } from "gt-react-native";

import type { AppSymbolName } from "../../components/ui/AppSymbol";
import type { ConnectionsTab } from "../connection/DeviceNavigation";

/**
 * The root navigation surface hosts the destinations that already live at the
 * app root: the three Connections tabs and Settings. Mirror and Terminal are
 * session routes (they need a chosen Mac) and keep their own full-screen
 * chrome, so they are never tabs.
 */
export type RootNavigationDestinationId = ConnectionsTab | "settings";

export interface RootNavigationDestination {
  readonly id: RootNavigationDestinationId;
  readonly label: string | Msg;
  readonly icon: AppSymbolName;
}

export const ROOT_NAVIGATION_DESTINATIONS: readonly RootNavigationDestination[] = [
  {
    id: "favorites",
    label: msg({ context: "root navigation tab, saved Macs marked as favorites" })`Favorites`,
    icon: "star",
  },
  {
    id: "devices",
    label: msg({ context: "root navigation tab, every saved Mac" })`Devices`,
    icon: "desktopcomputer",
  },
  {
    id: "windows",
    label: msg({ context: "root navigation tab, shareable Mac windows" })`Windows`,
    icon: "macwindow",
  },
  {
    id: "settings",
    label: msg({ context: "root navigation tab, app settings" })`Settings`,
    icon: "gearshape",
  },
];

/** Screens that own the whole surface and keep their own chrome. */
const FULL_SCREEN_ROUTES: ReadonlySet<string> = new Set(["Mirror", "HomeTerminal", "SendFiles"]);

export function shouldShowRootNavigation(routeName: string | undefined): boolean {
  return routeName !== undefined && !FULL_SCREEN_ROUTES.has(routeName);
}

/**
 * Adding a Mac starts from the Connections home, which owns the pairing sheet.
 * Settings pages keep the navigation chrome but have nothing to pair from.
 */
export function canComposeOnRoute(routeName: string | undefined): boolean {
  return routeName === "Connections";
}

export function activeRootDestinationId(
  routeName: string | undefined,
  homeTab: ConnectionsTab,
): RootNavigationDestinationId | null {
  if (routeName === "Connections") return homeTab;
  if (routeName?.startsWith("Settings")) return "settings";
  return null;
}

export function isHomeTabDestination(id: RootNavigationDestinationId): id is ConnectionsTab {
  return id !== "settings";
}
