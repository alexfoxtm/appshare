import { requireNativeView } from "expo";
import { useGT } from "gt-react-native";
import {
  processColor,
  useWindowDimensions,
  View,
  type NativeSyntheticEvent,
  type ViewProps,
} from "react-native";

import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import {
  ANDROID_FLOATING_TABS as FLOATING,
  androidNavigationColors,
} from "../../lib/androidNavigationColors";
import {
  useAndroidFloatingTabs,
  useAppearancePreferences,
} from "../settings/appearance/AppearancePreferencesProvider";

export type ConnectionsTab = "favorites" | "devices" | "windows";

const TABS: readonly ConnectionsTab[] = ["favorites", "devices", "windows"];

interface NativeNavigationProps extends ViewProps {
  readonly rail: boolean;
  readonly floating: boolean;
  readonly tabs: readonly string[];
  readonly tabTitles: Readonly<Record<string, string>>;
  readonly expandedTabTitles: Readonly<Record<string, string>>;
  readonly newThreadTitle: string;
  readonly selectedTab: string;
  readonly dark: boolean;
  readonly textScale: number;
  readonly newEnabled: boolean;
  readonly safeAreaTop: number;
  readonly safeAreaBottom: number;
  readonly headerHeight: number;
  readonly containerColor: number;
  readonly selectedColor: number;
  readonly indicatorColor: number;
  readonly unselectedColor: number;
  readonly actionColor: number;
  readonly actionContentColor: number;
  readonly onTabSelected: (event: NativeSyntheticEvent<{ readonly tab: string }>) => void;
}

const NativeNavigation = requireNativeView<NativeNavigationProps>("T3WorkspaceNavigation");

function nativeColor(value: string) {
  const color = processColor(value);
  return typeof color === "number" ? color : 0;
}

/**
 * The same native Compose navigation T3 Code uses on Android: a floating One UI pill on
 * Samsung (or when chosen in Appearance), the standard Material 3 navigation bar otherwise.
 */
export function ConnectionsTabBar(props: {
  readonly tab: ConnectionsTab;
  readonly onChange: (tab: ConnectionsTab) => void;
  readonly dark: boolean;
  readonly bottomInset: number;
  readonly leftInset: number;
  readonly rightInset: number;
}) {
  const gt = useGT();
  const floating = useAndroidFloatingTabs();
  const { themeVariables } = useAppearancePreferences();
  const { scale, fabSize } = useAndroidControlSizing();
  const window = useWindowDimensions();
  const colors = androidNavigationColors(themeVariables, false, floating);
  const titles: Record<ConnectionsTab, string> = {
    favorites: gt`Favorites`,
    devices: gt`Devices`,
    windows: gt`Windows`,
  };
  const left = Math.max(props.leftInset, FLOATING.edge);
  const right = Math.max(props.rightInset, FLOATING.edge);

  const navigation = (
    <NativeNavigation
      rail={false}
      floating={floating}
      tabs={TABS}
      tabTitles={titles}
      expandedTabTitles={titles}
      newThreadTitle=""
      selectedTab={props.tab}
      dark={props.dark}
      textScale={scale}
      newEnabled={false}
      safeAreaTop={0}
      safeAreaBottom={props.bottomInset}
      headerHeight={0}
      containerColor={nativeColor(colors.containerColor)}
      selectedColor={nativeColor(colors.selectedColor)}
      indicatorColor={nativeColor(colors.indicatorColor)}
      unselectedColor={nativeColor(colors.unselectedColor)}
      actionColor={nativeColor(themeVariables["--color-primary"])}
      actionContentColor={nativeColor(themeVariables["--color-primary-foreground"])}
      onTabSelected={(event) => {
        const tab = event.nativeEvent.tab;
        if (TABS.includes(tab as ConnectionsTab)) props.onChange(tab as ConnectionsTab);
      }}
      style={
        floating
          ? {
              width: window.width - left - right + 2 * FLOATING.shadow,
              height: fabSize + 2 * FLOATING.shadow,
            }
          : { height: 80 * Math.max(1, scale) }
      }
    />
  );

  if (floating) {
    return (
      <View
        pointerEvents="box-none"
        style={{
          position: "absolute",
          left: left - FLOATING.shadow,
          right: 0,
          bottom: props.bottomInset + FLOATING.bottom - FLOATING.shadow,
          alignItems: "flex-start",
        }}
      >
        {navigation}
      </View>
    );
  }

  return (
    <View
      style={{
        backgroundColor: colors.containerColor,
        paddingBottom: props.bottomInset,
        paddingLeft: props.leftInset,
        paddingRight: props.rightInset,
      }}
    >
      {navigation}
    </View>
  );
}
