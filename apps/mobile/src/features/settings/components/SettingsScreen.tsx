import { useRoute } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useState, type ReactNode } from "react";
import { TextInput, View } from "react-native";
import { useKeyboardState } from "react-native-keyboard-controller";
import { useSafeAreaInsets, SafeAreaInsetsContext } from "react-native-safe-area-context";

import { AppBar } from "../../../components/ui/AppBar";
import type { AppBarProps, AppBarSearch } from "../../../components/ui/AppBar.types";
import { AppText as Text } from "../../../components/ui/AppText";
import {
  DuoEdgeRail,
  DuoEdgeRailButton,
  DuoEdgeRailDivider,
  useDuoEdgeRail,
  useDuoEdgeRailInset,
} from "../../../components/ui/DuoEdgeRail";
import { ScreenContent as SettingsScreenContent } from "../../../components/ui/ScreenContent";
import { DUO_RAIL_GAP } from "../../../lib/duoRail";
import { useWorkspaceTabControls } from "../../layout/workspace/WorkspaceTabsContext";
import { useDeviceType } from "../../../native/native-layout-metrics";
import { useCompactWorkspaceTabs } from "../../layout/workspace/useSystemWorkspaceTabBar";
import { useSettingsPageBack } from "../useSettingsPageBack";
import {
  ScreenScrollViewBottomInset,
  ScreenScrollViewSurface,
} from "../../../components/ui/ScreenScrollView";

export { SettingsScreenContent };

export function SettingsScreen(
  props: Pick<
    AppBarProps,
    "title" | "actions" | "refresh" | "trailing" | "search" | "menus" | "guardBack"
  > & {
    readonly children: ReactNode;
    readonly workspaceRoot?: boolean;
  },
) {
  const route = useRoute();
  const workspace = useWorkspaceTabControls();
  const deviceType = useDeviceType();
  const compactTabs = useCompactWorkspaceTabs();
  const back = useSettingsPageBack();
  const cover = deviceType === "duo-folded";
  // Opened as a workspace tab, the Settings list has nothing to go back to.
  const workspaceRoot = props.workspaceRoot || (workspace !== null && route.name === "Settings");

  const surfaceClassName = workspaceRoot || cover ? "bg-screen" : "bg-sheet";
  const duoRail = useDuoEdgeRail();
  const onBack = workspaceRoot ? undefined : back;

  // On the Duo every control sits on the edge rail instead of a system header.
  // Menus still need their native header host, so only they keep the bar.
  if (duoRail && !props.menus?.length) {
    return (
      <SettingsDuoPage
        title={props.title}
        onBack={onBack}
        search={props.search}
        actions={props.actions}
        refresh={props.refresh}
        trailing={props.trailing}
        surfaceClassName={surfaceClassName}
      >
        {props.children}
      </SettingsDuoPage>
    );
  }

  return (
    <View collapsable={false} className={`flex-1 ${surfaceClassName}`}>
      <AppBar
        title={props.title}
        actions={props.actions}
        refresh={props.refresh}
        search={props.search}
        trailing={props.trailing}
        menus={props.menus}
        onBack={workspaceRoot ? undefined : back}
        guardBack={props.guardBack}
        hideBottomBorder
      />
      <ScreenScrollViewBottomInset value={deviceType === "pad" || compactTabs ? 80 : 0}>
        <ScreenScrollViewSurface value={surfaceClassName}>
          <SettingsScreenContent>{props.children}</SettingsScreenContent>
        </ScreenScrollViewSurface>
      </ScreenScrollViewBottomInset>
    </View>
  );
}

/** A Settings page on the Duo: a plain heading, the content, and the edge rail. */
function SettingsDuoPage(props: {
  readonly title: string;
  readonly onBack: (() => void) | undefined;
  readonly search: AppBarSearch | undefined;
  readonly actions: AppBarProps["actions"];
  readonly refresh: AppBarProps["refresh"];
  readonly trailing: AppBarProps["trailing"];
  readonly surfaceClassName: string;
  readonly children: ReactNode;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const keyboardHeight = useKeyboardState((state) => (state.isVisible ? state.height : 0));
  const [searchOpen, setSearchOpen] = useState(() => (props.search?.value ?? "") !== "");
  const search = props.search;
  // The rail and the content resolve the same viewport: while the search field
  // owns the keyboard, both reserve for it.
  const railInset = useDuoEdgeRailInset(undefined, search && searchOpen ? keyboardHeight : 0);
  const toggleSearch = () => {
    if (!search) return;
    if (searchOpen) {
      search.onChangeText("");
      search.onClear?.();
    }
    setSearchOpen(!searchOpen);
  };
  const hasRailAction =
    search !== undefined ||
    (props.actions?.length ?? 0) > 0 ||
    props.refresh !== undefined ||
    props.trailing !== undefined;
  const railItems = props.onBack !== undefined || hasRailAction;
  // The rail reserves one right band: its design column or the system's right
  // safe area, whichever is wider. Without rail items only the system's own
  // inset remains, so no empty design column is reserved.
  const reservedRight = railItems ? railInset : insets.right;
  // The narrowed body no longer owns any right safe area; page padding inside
  // it must not charge the same band a second time.
  const localInsets = { ...insets, right: Math.max(0, insets.right - reservedRight) };
  return (
    <View collapsable={false} className={`flex-1 ${props.surfaceClassName}`}>
      <View
        style={{
          paddingTop: insets.top + 6,
          paddingLeft: insets.left + 20,
          paddingRight: 20,
          marginRight: reservedRight,
        }}
      >
        <Text
          accessibilityRole="header"
          className="font-t3-bold text-foreground"
          // No line cap or fixed line height: at accessibility type sizes the
          // heading wraps and the bar grows instead of clipping it.
          style={{ minHeight: 48, fontSize: 24 }}
        >
          {props.title}
        </Text>
        {search && searchOpen ? (
          <TextInput
            ref={search.inputRef}
            accessibilityLabel={search.accessibilityLabel ?? search.placeholder}
            autoCapitalize="none"
            autoFocus
            className="mb-2 min-h-11 rounded-xl bg-subtle px-3.5 text-base text-foreground"
            onChangeText={search.onChangeText}
            onSubmitEditing={search.onSubmit}
            placeholder={search.placeholder}
            returnKeyType="search"
            value={search.value}
          />
        ) : null}
      </View>
      <View style={{ flex: 1, marginRight: reservedRight }}>
        <SafeAreaInsetsContext value={localInsets}>
          <ScreenScrollViewBottomInset value={0}>
            <ScreenScrollViewSurface value={props.surfaceClassName}>
              <SettingsScreenContent>{props.children}</SettingsScreenContent>
            </ScreenScrollViewSurface>
          </ScreenScrollViewBottomInset>
        </SafeAreaInsetsContext>
      </View>
      {railItems ? (
        <DuoEdgeRail
          testID="settings-duo-rail"
          keyboardHeight={search && searchOpen ? keyboardHeight : 0}
        >
          {props.onBack ? (
            <DuoEdgeRailButton label={gt`Back`} icon="chevron.left" onPress={props.onBack} />
          ) : null}
          {props.onBack && hasRailAction ? <DuoEdgeRailDivider /> : null}
          {search ? (
            <DuoEdgeRailButton
              label={
                searchOpen
                  ? (search.clearAccessibilityLabel ?? gt`Clear search`)
                  : (search.accessibilityLabel ?? search.placeholder)
              }
              icon={searchOpen ? "xmark" : "magnifyingglass"}
              onPress={toggleSearch}
            />
          ) : null}
          {props.actions?.map((action) => (
            <DuoEdgeRailButton
              key={action.accessibilityLabel}
              label={action.accessibilityLabel}
              icon={action.icon}
              disabled={action.disabled || action.loading}
              onPress={action.onPress}
            />
          ))}
          {props.refresh ? (
            <DuoEdgeRailButton
              label={props.refresh.accessibilityLabel}
              icon="arrow.clockwise"
              disabled={props.refresh.disabled}
              onPress={props.refresh.onPress}
            />
          ) : null}
          {props.trailing !== undefined ? (
            <View style={{ alignItems: "center", gap: DUO_RAIL_GAP }}>{props.trailing}</View>
          ) : null}
        </DuoEdgeRail>
      ) : null}
    </View>
  );
}
