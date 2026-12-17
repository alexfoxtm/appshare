import { useGT } from "gt-react-native";
import { Pressable, StyleSheet, View } from "react-native";

import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";

export type ConnectionsTab = "favorites" | "devices" | "windows";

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
  const gt = useGT();
  const muted = props.dark ? "rgba(255, 255, 255, 0.55)" : "rgba(0, 0, 0, 0.6)";
  const active = props.dark ? ACTIVE_TAB_COLOR_DARK : ACTIVE_TAB_COLOR_LIGHT;
  const tabs: ReadonlyArray<{
    readonly id: ConnectionsTab;
    readonly icon: AppSymbolName;
    readonly label: string;
  }> = [
    { id: "favorites", icon: "star", label: gt`Favorites` },
    { id: "devices", icon: "desktopcomputer", label: gt`Devices` },
    { id: "windows", icon: "macwindow", label: gt`Windows` },
  ];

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
