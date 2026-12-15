import { msg, useMessages } from "gt-react-native";
import type { ReactNode } from "react";
import { Pressable, useWindowDimensions, View } from "react-native";
import { useSafeAreaInsets, type EdgeInsets } from "react-native-safe-area-context";

import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import { resolveAndroidNavigationLayout } from "../../lib/androidNavigationStyle";
import {
  useAppearancePreferences,
  useAndroidFloatingTabs,
} from "../settings/appearance/AppearancePreferencesProvider";
import {
  FLOATING_NAVIGATION,
  floatingNavigationBarWidth,
  floatingNavigationMetrics,
  NAVIGATION_RAIL_WIDTH,
  navigationRailFits,
} from "./floatingNavigationMetrics";
import { navigationChromeColors, type NavigationChromeColors } from "./navigationChromeColors";
import {
  ROOT_NAVIGATION_DESTINATIONS,
  type RootNavigationDestinationId,
} from "./navigationDestinations";

const ADD_MAC = msg({ context: "navigation compose action, pair a new Mac" })`Add Mac`;

export interface AndroidNavigationProps {
  readonly activeId: RootNavigationDestinationId | null;
  readonly onSelect: (id: RootNavigationDestinationId) => void;
  readonly onCompose: () => void;
  /** Pairing is available, so the compose action has something to open. */
  readonly canCompose: boolean;
}

interface NavigationItem {
  readonly id: RootNavigationDestinationId;
  readonly icon: AppSymbolName;
  readonly label: string;
}

/** Material chrome navigates only; the compose action lives in its own FAB. */
interface MaterialNavigationProps {
  readonly activeId: RootNavigationDestinationId | null;
  readonly onSelect: (id: RootNavigationDestinationId) => void;
  readonly insets: EdgeInsets;
}

type NavigationVariant = "floating" | "bar" | "rail";

function useNavigationItems(): readonly NavigationItem[] {
  const m = useMessages();
  return ROOT_NAVIGATION_DESTINATIONS.map((destination) => ({
    id: destination.id,
    icon: destination.icon,
    label: m(destination.label),
  }));
}

function NavigationItemView(props: {
  readonly item: NavigationItem;
  readonly active: boolean;
  readonly variant: NavigationVariant;
  readonly colors: NavigationChromeColors;
  readonly height: number;
  readonly scale: number;
  readonly onPress: () => void;
}) {
  const rail = props.variant === "rail";
  const indicatorHeight = rail ? 32 : Math.max(24, Math.min(28, props.height - 22));
  const tint = props.active ? props.colors.selectedColor : props.colors.unselectedColor;
  // A pill squeezed to its 48dp floor keeps icons only; the item still has an
  // accessibility label, so nothing is lost for TalkBack.
  const showLabel = props.variant !== "floating" || props.height >= 56;
  return (
    <Pressable
      accessibilityRole="tab"
      accessibilityLabel={props.item.label}
      accessibilityState={{ selected: props.active }}
      onPress={props.onPress}
      testID={`navigation-destination-${props.item.id}`}
      style={{
        flex: 1,
        minHeight: 48,
        alignItems: "center",
        justifyContent: "center",
        gap: 3,
        paddingVertical: 4,
      }}
    >
      <View
        style={{
          height: indicatorHeight,
          minWidth: rail ? 56 : 40,
          paddingHorizontal: 8,
          borderRadius: indicatorHeight / 2,
          alignItems: "center",
          justifyContent: "center",
          backgroundColor: props.active ? props.colors.indicatorColor : "transparent",
        }}
      >
        <SymbolView name={props.item.icon} size={rail ? 24 : 22} tintColor={tint} />
      </View>
      <Text
        numberOfLines={1}
        style={{
          fontSize: Math.round((rail ? 12 : 11) * props.scale),
          lineHeight: Math.round((rail ? 15 : 14) * props.scale),
          color: tint,
        }}
      >
        {showLabel ? props.item.label : null}
      </Text>
    </Pressable>
  );
}

/**
 * One UI: a floating pill over the page with the compose button beside it, or
 * above it when the row cannot hold four touch targets. The row is absolutely
 * positioned so content scrolls beneath it.
 */
function OneUiFloatingNavigation(props: AndroidNavigationProps & { readonly insets: EdgeInsets }) {
  const items = useNavigationItems();
  const m = useMessages();
  const { scale, fabSize } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const { width } = useWindowDimensions();
  const colors = navigationChromeColors(themeVariables, "floating");
  const paneWidth = floatingNavigationBarWidth(width, props.insets.left, props.insets.right);
  const metrics = floatingNavigationMetrics({
    count: items.length,
    scale,
    fabSize,
    paneWidth,
  });
  const compose = props.canCompose ? (
    <Pressable
      testID="navigation-compose"
      accessibilityRole="button"
      accessibilityLabel={m(ADD_MAC)}
      onPress={props.onCompose}
      style={{
        width: fabSize,
        height: fabSize,
        borderRadius: fabSize / 2,
        alignItems: "center",
        justifyContent: "center",
        backgroundColor: themeVariables["--color-primary"],
        elevation: FLOATING_NAVIGATION.shadow,
        ...(metrics.stacked ? { alignSelf: "flex-end" as const } : {}),
      }}
    >
      <SymbolView
        name="plus"
        size={Math.round(26 * scale)}
        tintColor={themeVariables["--color-primary-foreground"]}
      />
    </Pressable>
  ) : null;
  return (
    <View
      testID="one-ui-navigation"
      pointerEvents="box-none"
      style={{
        position: "absolute",
        left: Math.max(props.insets.left, FLOATING_NAVIGATION.edge),
        right: Math.max(props.insets.right, 0),
        bottom: props.insets.bottom + FLOATING_NAVIGATION.bottom,
        alignItems: "flex-start",
      }}
    >
      <View
        testID="one-ui-actions"
        style={{
          flexDirection: metrics.stacked ? "column" : "row",
          alignItems: metrics.stacked ? "stretch" : "center",
          gap: FLOATING_NAVIGATION.gap,
        }}
      >
        {metrics.stacked ? compose : null}
        <View
          testID="one-ui-pill"
          accessibilityRole="tablist"
          style={{
            width: metrics.pillWidth,
            height: metrics.height,
            flexDirection: "row",
            alignItems: "center",
            paddingHorizontal: metrics.pillPadding,
            borderRadius: metrics.height / 2,
            borderWidth: 1,
            borderColor: themeVariables["--color-border"],
            backgroundColor: colors.containerColor,
            elevation: FLOATING_NAVIGATION.shadow,
          }}
        >
          {items.map((item) => (
            <NavigationItemView
              key={item.id}
              item={item}
              active={props.activeId === item.id}
              variant="floating"
              colors={colors}
              height={metrics.height}
              scale={scale}
              onPress={() => props.onSelect(item.id)}
            />
          ))}
        </View>
        {metrics.stacked ? null : compose}
      </View>
    </View>
  );
}

function MaterialBottomNavigation(props: MaterialNavigationProps) {
  const items = useNavigationItems();
  const { scale } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const colors = navigationChromeColors(themeVariables, "bar");
  return (
    <View
      testID="material-navigation-bar"
      accessibilityRole="tablist"
      style={{
        flexDirection: "row",
        backgroundColor: colors.containerColor,
        borderTopWidth: 1,
        borderTopColor: themeVariables["--color-border"],
        paddingTop: 8,
        paddingBottom: props.insets.bottom,
        paddingLeft: props.insets.left,
        paddingRight: props.insets.right,
      }}
    >
      {items.map((item) => (
        <NavigationItemView
          key={item.id}
          item={item}
          active={props.activeId === item.id}
          variant="bar"
          colors={colors}
          height={64}
          scale={scale}
          onPress={() => props.onSelect(item.id)}
        />
      ))}
    </View>
  );
}

function MaterialNavigationRail(props: MaterialNavigationProps) {
  const items = useNavigationItems();
  const { scale } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const colors = navigationChromeColors(themeVariables, "rail");
  return (
    <View
      testID="material-navigation-rail"
      accessibilityRole="tablist"
      style={{
        width: NAVIGATION_RAIL_WIDTH + props.insets.left,
        alignItems: "center",
        gap: 12,
        backgroundColor: colors.containerColor,
        borderRightWidth: 1,
        borderRightColor: themeVariables["--color-border"],
        paddingTop: props.insets.top + 16,
        paddingBottom: props.insets.bottom + 16,
        paddingLeft: props.insets.left,
      }}
    >
      {items.map((item) => (
        <View key={item.id} style={{ width: NAVIGATION_RAIL_WIDTH }}>
          <NavigationItemView
            item={item}
            active={props.activeId === item.id}
            variant="rail"
            colors={colors}
            height={64}
            scale={scale}
            onPress={() => props.onSelect(item.id)}
          />
        </View>
      ))}
    </View>
  );
}

function MaterialExtendedFab(props: {
  readonly bottomInset: number;
  readonly onPress: () => void;
}) {
  const m = useMessages();
  const { scale, fabSize } = useAndroidControlSizing();
  const { themeVariables } = useAppearancePreferences();
  const insets = useSafeAreaInsets();
  return (
    <Pressable
      testID="material-extended-fab"
      accessibilityRole="button"
      accessibilityLabel={m(ADD_MAC)}
      onPress={props.onPress}
      style={{
        position: "absolute",
        right: insets.right + 16,
        bottom: props.bottomInset + 16,
        height: fabSize,
        flexDirection: "row",
        alignItems: "center",
        gap: 8,
        paddingHorizontal: 20,
        borderRadius: 16,
        backgroundColor: themeVariables["--color-primary"],
        elevation: 6,
      }}
    >
      <SymbolView
        name="plus"
        size={Math.round(22 * scale)}
        tintColor={themeVariables["--color-primary-foreground"]}
      />
      <Text
        style={{
          fontSize: Math.round(14 * scale),
          color: themeVariables["--color-primary-foreground"],
        }}
      >
        {m(ADD_MAC)}
      </Text>
    </Pressable>
  );
}

/**
 * The shared navigation surface around the root stack. The stack stays in the
 * same slot for every route and style; only the chrome around it changes, so
 * switching tabs, entering Mirror or going from bar to rail never remounts a
 * screen. One UI floats a pill with a separate compose button; Material uses a
 * standard bottom bar, a wide-screen rail and an extended FAB.
 */
export function AndroidNavigationSurface(
  props: AndroidNavigationProps & { readonly visible: boolean; readonly children: ReactNode },
) {
  const floatingTabs = useAndroidFloatingTabs();
  const { width, height } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const { scale } = useAndroidControlSizing();
  const preferredLayout = resolveAndroidNavigationLayout(
    width,
    floatingTabs ? "one-ui" : "material",
  );
  // A rail that cannot show four labelled destinations in a short split gives
  // way to the bottom bar, which keeps every target reachable.
  const layout =
    preferredLayout === "material-rail" &&
    !navigationRailFits({
      count: ROOT_NAVIGATION_DESTINATIONS.length,
      scale,
      height,
      topInset: insets.top,
      bottomInset: insets.bottom,
    })
      ? "material-bar"
      : preferredLayout;
  const rail = props.visible && layout === "material-rail";
  const bar = props.visible && layout === "material-bar";
  const pill = props.visible && layout === "one-ui-floating";
  const fab = props.visible && layout !== "one-ui-floating" && props.canCompose;
  return (
    <View style={{ flex: 1, flexDirection: rail ? "row" : "column" }}>
      {rail ? (
        <MaterialNavigationRail
          activeId={props.activeId}
          onSelect={props.onSelect}
          insets={insets}
        />
      ) : null}
      <View style={{ flex: 1 }}>
        {props.children}
        {fab ? (
          <MaterialExtendedFab bottomInset={bar ? 0 : insets.bottom} onPress={props.onCompose} />
        ) : null}
      </View>
      {bar ? (
        <MaterialBottomNavigation
          activeId={props.activeId}
          onSelect={props.onSelect}
          insets={insets}
        />
      ) : null}
      {pill ? (
        <OneUiFloatingNavigation
          activeId={props.activeId}
          canCompose={props.canCompose}
          onCompose={props.onCompose}
          onSelect={props.onSelect}
          insets={insets}
        />
      ) : null}
    </View>
  );
}
