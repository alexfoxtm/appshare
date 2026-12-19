import { useGT } from "gt-react-native";
import { useState, type ReactNode } from "react";
import { Pressable, StyleSheet, View } from "react-native";
import { Tabs } from "react-native-screens";

import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";

export type ConnectionsTab = "favorites" | "devices" | "windows";

function useConnectionsTabs(): ReadonlyArray<{
  readonly id: ConnectionsTab;
  readonly icon: "star" | "desktopcomputer" | "macwindow";
  readonly label: string;
}> {
  const gt = useGT();
  return [
    { id: "favorites", icon: "star", label: gt`Favorites` },
    { id: "devices", icon: "desktopcomputer", label: gt`Devices` },
    { id: "windows", icon: "macwindow", label: gt`Windows` },
  ];
}

/**
 * The home tabs as the system's own bar: the labeled sidebar where the Duo's bar
 * stands vertically, the plain tab bar elsewhere. Only the selected tab draws the list.
 */
export function ConnectionsSystemTabs(props: {
  readonly tab: ConnectionsTab;
  readonly onChange: (tab: ConnectionsTab) => void;
  readonly children: ReactNode;
}) {
  const tabs = useConnectionsTabs();
  const metrics = useNativeLayoutMetrics();
  const verticalBar = (metrics?.verticalBarEdge ?? "none") !== "none";
  // The provenance of the last selection native confirmed; a request builds on it.
  const [provenance, setProvenance] = useState(0);
  return (
    <Tabs.Host
      navStateRequest={{ selectedScreenKey: props.tab, baseProvenance: provenance }}
      onTabSelected={({ nativeEvent }) => {
        setProvenance(nativeEvent.provenance);
        const next = tabs.find((item) => item.id === nativeEvent.selectedScreenKey);
        if (next && next.id !== props.tab) props.onChange(next.id);
      }}
      ios={
        verticalBar
          ? { tabBarControllerMode: "tabSidebar", tabBarSidebarPreferredPlacement: "sidebar" }
          : undefined
      }
    >
      {tabs.map((item) => (
        <Tabs.Screen
          key={item.id}
          screenKey={item.id}
          title={item.label}
          ios={{ icon: { type: "sfSymbol", name: item.icon } }}
        >
          {props.tab === item.id ? props.children : null}
        </Tabs.Screen>
      ))}
    </Tabs.Host>
  );
}

const ACTIVE_TAB_COLOR_DARK = "#4C9AFF";
const ACTIVE_TAB_COLOR_LIGHT = "#0A66D6";

export function ConnectionsTabBar(props: {
  readonly tab: ConnectionsTab;
  readonly onChange: (tab: ConnectionsTab) => void;
  readonly dark: boolean;
  readonly bottomInset: number;
  readonly leftInset: number;
  readonly rightInset: number;
}) {
  const tabs = useConnectionsTabs();
  const muted = props.dark ? "rgba(255, 255, 255, 0.55)" : "rgba(0, 0, 0, 0.6)";
  const active = props.dark ? ACTIVE_TAB_COLOR_DARK : ACTIVE_TAB_COLOR_LIGHT;
  return (
    <View
      accessibilityRole="tablist"
      style={{
        flexDirection: "row",
        borderTopWidth: StyleSheet.hairlineWidth,
        borderTopColor: props.dark ? "rgba(255, 255, 255, 0.16)" : "rgba(0, 0, 0, 0.12)",
        paddingBottom: props.bottomInset,
        paddingLeft: props.leftInset,
        paddingRight: props.rightInset,
        backgroundColor: props.dark ? "#000000" : "#ffffff",
      }}
    >
      {tabs.map((item) => {
        const selected = props.tab === item.id;
        const color = selected ? active : muted;
        return (
          <Pressable
            key={item.id}
            accessibilityLabel={item.label}
            accessibilityRole="tab"
            accessibilityState={{ selected }}
            onPress={() => props.onChange(item.id)}
            style={{
              flex: 1,
              minHeight: 52,
              alignItems: "center",
              justifyContent: "center",
              gap: 3,
              paddingTop: 8,
              paddingBottom: 6,
            }}
          >
            <SymbolView name={item.icon} size={22} tintColor={color} />
            <Text
              className={selected ? "font-t3-semibold" : undefined}
              numberOfLines={2}
              style={{ fontSize: 12, color, textAlign: "center" }}
            >
              {item.label}
            </Text>
          </Pressable>
        );
      })}
    </View>
  );
}
