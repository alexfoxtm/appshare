import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { View } from "react-native";
import { useKeyboardState } from "react-native-keyboard-controller";

import {
  DuoEdgeRail,
  DuoEdgeRailButton,
  DuoEdgeRailDivider,
} from "../../components/ui/DuoEdgeRail";
import { DUO_RAIL_GAP } from "../../lib/duoRail";
import type { ConnectionsTab } from "./DeviceNavigation";

/**
 * Home on the iPhone Duo: every control on the right-edge rail. Back, then the
 * three tabs, then the screen's actions; Appearance settings sits at the foot.
 */
export function ConnectionsDuoRail(props: {
  readonly onBack: (() => void) | null;
  readonly tab: ConnectionsTab;
  readonly onChangeTab: (tab: ConnectionsTab) => void;
  readonly searchOpen: boolean;
  readonly onToggleSearch: () => void;
  readonly layout: "grid" | "list";
  readonly onToggleLayout: () => void;
  readonly onAddMac: (() => void) | null;
  readonly onNetwork: () => void;
  readonly onAppearance: () => void;
  readonly appearanceGlyph: ReactNode;
  /** A modal owns the foreground; the rail keeps its place but leaves the a11y tree. */
  readonly hidden?: boolean;
}) {
  const gt = useGT();
  const keyboardHeight = useKeyboardState((state) => (state.isVisible ? state.height : 0));
  const tabs: ReadonlyArray<{
    readonly id: ConnectionsTab;
    readonly icon: "star" | "desktopcomputer" | "macwindow";
    readonly label: string;
  }> = [
    { id: "favorites", icon: "star", label: gt`Favorites` },
    { id: "devices", icon: "desktopcomputer", label: gt`Devices` },
    { id: "windows", icon: "macwindow", label: gt`Windows` },
  ];
  return (
    <DuoEdgeRail
      testID="connections-duo-rail"
      hidden={props.hidden}
      keyboardHeight={props.searchOpen ? keyboardHeight : 0}
      bottom={
        <DuoEdgeRailButton label={gt`Appearance settings`} onPress={props.onAppearance}>
          {props.appearanceGlyph}
        </DuoEdgeRailButton>
      }
    >
      {props.onBack ? (
        <>
          <DuoEdgeRailButton label={gt`Back`} icon="chevron.left" onPress={props.onBack} />
          <DuoEdgeRailDivider />
        </>
      ) : null}
      <View accessibilityRole="tablist" style={{ alignItems: "center", gap: DUO_RAIL_GAP }}>
        {tabs.map((item) => (
          <DuoEdgeRailButton
            key={item.id}
            label={item.label}
            icon={item.icon}
            selected={props.tab === item.id}
            onPress={() => props.onChangeTab(item.id)}
          />
        ))}
      </View>
      <DuoEdgeRailDivider />
      <DuoEdgeRailButton
        label={props.searchOpen ? gt`Clear search` : gt`Search`}
        icon={props.searchOpen ? "xmark" : "magnifyingglass"}
        onPress={props.onToggleSearch}
      />
      <DuoEdgeRailButton
        label={props.layout === "grid" ? gt`Show list view` : gt`Show grid view`}
        icon={props.layout === "grid" ? "list.number" : "square.grid.2x2"}
        onPress={props.onToggleLayout}
      />
      {props.onAddMac ? (
        <DuoEdgeRailButton label={gt`Add Mac`} icon="plus" onPress={props.onAddMac} />
      ) : null}
      <DuoEdgeRailButton
        label={gt`AppShare Network`}
        icon="point.3.connected.trianglepath.dotted"
        onPress={props.onNetwork}
      />
    </DuoEdgeRail>
  );
}
