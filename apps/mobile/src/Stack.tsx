import { createNativeStackNavigator } from "@react-navigation/native-stack";
import type { RouteProp } from "@react-navigation/native";
import { useAtomValue } from "@effect/atom-react";
import { AsyncResult } from "effect/reactivity";
import { Platform } from "react-native";
import { useCallback } from "react";

import { ConnectionsRouteScreen } from "./features/connection/ConnectionsRouteScreen";
import type { HomeSelection } from "./features/connection/savedMacs";
import type { TerminalSelection } from "./features/connection/terminalSelection";
import { FilesRouteScreen } from "./features/files/FilesRouteScreen";
import { FILES_ROUTE_OPTIONS } from "./features/files/filesRouteOptions";
import { MirrorRouteScreen } from "./features/mirror/MirrorRouteScreen";
import { SendFilesRouteScreen } from "./features/send-files/SendFilesRouteScreen";
import type { SendSelection } from "./features/send-files/sendFilesSelection";
import {
  rememberMirrorDisplay,
  rememberMirrorQuality,
  rememberMirrorZoomMode,
} from "./persistence/mobile-preferences";
import type { MirrorZoomMode } from "./features/mirror/mirrorZoomMode";
import { mobilePreferencesAtom, saveMobilePreferences } from "./state/preferences";
import { useAtomCommand } from "./state/use-atom-command";
import { HomeTerminalRouteScreen } from "./features/terminal/HomeTerminalRouteScreen";
import { SettingsAppShareNetworkRouteScreen } from "./features/settings/appshare-network/SettingsAppShareNetworkRouteScreen";
import { useAppearancePreferences } from "./features/settings/appearance/AppearancePreferencesProvider";
import { SettingsAppearanceRouteScreen } from "./features/settings/SettingsAppearanceRouteScreen";
import {
  SettingsOpenSourceLicenseRouteScreen,
  SettingsOpenSourceLicensesRouteScreen,
} from "./features/settings/SettingsOpenSourceLicensesRouteScreen";

export type RootStackParamList = {
  Connections: { compose?: number } | undefined;
  Mirror: { selection: HomeSelection };
  HomeTerminal: { selection: TerminalSelection };
  SendFiles: { selection: SendSelection };
  Files: undefined;
  SettingsAppearance: undefined;
  SettingsAppShareNetwork: undefined;
  SettingsOpenSourceLicenses: undefined;
  SettingsOpenSourceLicense: { entryKey: string };
};

declare global {
  namespace ReactNavigation {
    interface RootParamList extends RootStackParamList {}
  }
}

const Stack = createNativeStackNavigator<RootStackParamList>();

/**
 * The Mirror screen with its remembered display: the Mac's last shared
 * display preselects in the Display card (selection only, never an
 * automatic share). This lives beside the stack because the route screen
 * module stays free of the app runtime chain its unit tests cannot load.
 */
function MirrorScreenWithRememberedDisplay(props: {
  readonly route: RouteProp<RootStackParamList, "Mirror">;
}) {
  const preferencesResult = useAtomValue(mobilePreferencesAtom);
  const savePreferences = useAtomCommand(saveMobilePreferences);
  const macId = props.route.params?.selection.macId ?? "";
  const rememberedDisplayId = AsyncResult.isSuccess(preferencesResult)
    ? preferencesResult.value.mirrorLastDisplayByMac?.[macId]
    : undefined;
  const rememberedQuality = AsyncResult.isSuccess(preferencesResult)
    ? preferencesResult.value.mirrorQualityByMac?.[macId]
    : undefined;
  const rememberedZoomMode = AsyncResult.isSuccess(preferencesResult)
    ? preferencesResult.value.mirrorZoomModeByMac?.[macId]
    : undefined;
  const handleRememberDisplay = useCallback(
    (rememberedMacId: string, displayId: string) => {
      void savePreferences({
        transform: (current) => rememberMirrorDisplay(current, rememberedMacId, displayId),
      });
    },
    [savePreferences],
  );
  const handleRememberQuality = useCallback(
    (rememberedMacId: string, row: "maxFPS" | "captureScale", value: number | null) => {
      void savePreferences({
        transform: (current) => rememberMirrorQuality(current, rememberedMacId, row, value),
      });
    },
    [savePreferences],
  );
  const handleRememberZoomMode = useCallback(
    (rememberedMacId: string, mode: MirrorZoomMode) => {
      void savePreferences({
        transform: (current) => rememberMirrorZoomMode(current, rememberedMacId, mode),
      });
    },
    [savePreferences],
  );
  return (
    <MirrorRouteScreen
      route={props.route}
      rememberedDisplayId={rememberedDisplayId}
      onRememberDisplay={handleRememberDisplay}
      rememberedQuality={rememberedQuality}
      onRememberQuality={handleRememberQuality}
      rememberedZoomMode={rememberedZoomMode}
      onRememberZoomMode={handleRememberZoomMode}
    />
  );
}

export function RootStack({
  reconcileOrientation,
}: {
  reconcileOrientation: (settled: boolean) => void;
}) {
  const { themeAppearance } = useAppearancePreferences();
  return (
    <Stack.Navigator
      initialRouteName="Connections"
      screenOptions={{ headerShown: false }}
      screenListeners={{
        focus: () => reconcileOrientation(false),
        transitionEnd: () => reconcileOrientation(true),
        gestureCancel: () => reconcileOrientation(true),
      }}
    >
      <Stack.Screen name="Connections" component={ConnectionsRouteScreen} />
      <Stack.Screen
        name="Mirror"
        component={MirrorScreenWithRememberedDisplay}
        // The left edge belongs to the Mac's one-finger drags: no system
        // swipe-back here. Leaving still passes the Disconnect confirmation
        // via beforeRemove while the route owns a live session.
        options={{
          ...(Platform.OS === "ios"
            ? { orientation: "all" as const, statusBarStyle: "light" as const }
            : {}),
          gestureEnabled: false,
        }}
      />
      <Stack.Screen
        name="HomeTerminal"
        component={HomeTerminalRouteScreen}
        // The native Terminal lives below the navigator and shows through this
        // route, so the card must never paint over it. The Terminal owns every
        // gesture; a system swipe-back would pop its route mid-session.
        options={{
          ...(Platform.OS === "ios"
            ? {
                orientation: "all" as const,
                statusBarStyle: themeAppearance === "dark" ? ("light" as const) : ("dark" as const),
              }
            : {}),
          contentStyle: { backgroundColor: "transparent" },
          gestureEnabled: false,
        }}
      />
      <Stack.Screen
        name="SendFiles"
        component={SendFilesRouteScreen}
        // The route holds Back, the native swipe and the platform dismissal
        // through usePreventRemove while a send is running.
      />
      <Stack.Screen name="Files" component={FilesRouteScreen} options={FILES_ROUTE_OPTIONS} />
      <Stack.Screen name="SettingsAppearance" component={SettingsAppearanceRouteScreen} />
      <Stack.Screen name="SettingsAppShareNetwork" component={SettingsAppShareNetworkRouteScreen} />
      <Stack.Screen
        name="SettingsOpenSourceLicenses"
        component={SettingsOpenSourceLicensesRouteScreen}
      />
      <Stack.Screen
        name="SettingsOpenSourceLicense"
        component={SettingsOpenSourceLicenseRouteScreen}
      />
    </Stack.Navigator>
  );
}
