import { msg, useMessages } from "gt-react-native";
import type { ReactNode } from "react";
import { Pressable, useWindowDimensions, View } from "react-native";
import { useSafeAreaInsets, type EdgeInsets } from "react-native-safe-area-context";

import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { resolveAndroidNavigationLayout } from "../../lib/androidNavigationStyle";
import { cn } from "../../lib/cn";
import { useAndroidFloatingTabs } from "../settings/appearance/AppearancePreferencesProvider";
import {
  ROOT_NAVIGATION_DESTINATIONS,
  type RootNavigationDestinationId,
} from "./navigationDestinations";

const ADD_MAC = msg({ context: "navigation compose action, pair a new Mac" })`Add Mac`;

export interface AndroidNavigationProps {
  readonly activeId: RootNavigationDestinationId | null;
  readonly onSelect: (id: RootNavigationDestinationId) => void;
  readonly onCompose: () => void;
}

interface NavigationItem {
  readonly id: RootNavigationDestinationId;
  readonly icon: AppSymbolName;
  readonly label: string;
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
  readonly onPress: () => void;
}) {
  const rail = props.variant === "rail";
  return (
    <Pressable
      accessibilityRole="tab"
      accessibilityLabel={props.item.label}
      accessibilityState={{ selected: props.active }}
      onPress={props.onPress}
      testID={`navigation-destination-${props.item.id}`}
      className={cn(
        "items-center justify-center",
        rail ? "w-16 gap-1 py-2" : "flex-1 gap-0.5",
        props.variant === "floating" && "rounded-full py-1.5",
        props.variant === "bar" && "min-h-16",
      )}
    >
      <View
        className={cn(
          "items-center justify-center",
          rail ? "h-8 w-14 rounded-full" : "h-7 px-4",
          props.variant !== "rail" && "rounded-full",
          props.active && "bg-primary/15",
        )}
      >
        <SymbolView
          name={props.item.icon}
          size={rail ? 24 : 22}
          tintColorClassName={props.active ? "accent-primary-text" : "accent-foreground-muted"}
        />
      </View>
      <Text
        numberOfLines={1}
        className={cn(
          "font-t3-medium",
          rail || props.variant === "bar" ? "text-2xs" : "text-3xs",
          props.active ? "text-primary-text" : "text-foreground-muted",
        )}
      >
        {props.item.label}
      </Text>
    </Pressable>
  );
}

function OneUiFloatingNavigation(props: AndroidNavigationProps & { readonly insets: EdgeInsets }) {
  const items = useNavigationItems();
  const m = useMessages();
  return (
    <View
      testID="one-ui-navigation"
      className="flex-row items-center justify-center gap-3"
      style={{
        paddingTop: 6,
        paddingBottom: Math.max(props.insets.bottom, 8) + 12,
        paddingLeft: Math.max(props.insets.left, 16),
        paddingRight: Math.max(props.insets.right, 16),
      }}
    >
      <View
        accessibilityRole="tablist"
        className="h-16 max-w-[480px] flex-1 flex-row items-center gap-1 rounded-full border border-border bg-card px-2"
        style={{ elevation: 8 }}
      >
        {items.map((item) => (
          <NavigationItemView
            key={item.id}
            item={item}
            active={props.activeId === item.id}
            variant="floating"
            onPress={() => props.onSelect(item.id)}
          />
        ))}
      </View>
      <Pressable
        testID="navigation-compose"
        accessibilityRole="button"
        accessibilityLabel={m(ADD_MAC)}
        onPress={props.onCompose}
        className="size-14 items-center justify-center rounded-full bg-primary active:opacity-70"
        style={{ elevation: 8 }}
      >
        <SymbolView name="plus" size={26} tintColorClassName="accent-primary-foreground" />
      </Pressable>
    </View>
  );
}

function MaterialBottomNavigation(props: AndroidNavigationProps & { readonly insets: EdgeInsets }) {
  const items = useNavigationItems();
  return (
    <View
      testID="material-navigation-bar"
      accessibilityRole="tablist"
      className="flex-row border-t border-border bg-card"
      style={{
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
          onPress={() => props.onSelect(item.id)}
        />
      ))}
    </View>
  );
}

function MaterialNavigationRail(props: AndroidNavigationProps & { readonly insets: EdgeInsets }) {
  const items = useNavigationItems();
  return (
    <View
      testID="material-navigation-rail"
      accessibilityRole="tablist"
      className="items-center gap-2 border-r border-border bg-card"
      style={{
        width: 80 + props.insets.left,
        paddingTop: props.insets.top + 16,
        paddingBottom: props.insets.bottom + 16,
        paddingLeft: props.insets.left,
      }}
    >
      {items.map((item) => (
        <NavigationItemView
          key={item.id}
          item={item}
          active={props.activeId === item.id}
          variant="rail"
          onPress={() => props.onSelect(item.id)}
        />
      ))}
    </View>
  );
}

function MaterialExtendedFab(props: { readonly onPress: () => void }) {
  const m = useMessages();
  return (
    <Pressable
      testID="material-extended-fab"
      accessibilityRole="button"
      accessibilityLabel={m(ADD_MAC)}
      onPress={props.onPress}
      className="h-14 flex-row items-center gap-2 rounded-2xl bg-primary px-5 active:opacity-80"
      style={{ elevation: 6 }}
    >
      <SymbolView name="plus" size={22} tintColorClassName="accent-primary-foreground" />
      <Text className="text-sm font-t3-medium text-primary-foreground">{m(ADD_MAC)}</Text>
    </Pressable>
  );
}

/**
 * The shared Android navigation surface. One UI floats a pill with a separate
 * compose button; Material uses a standard bottom bar, a rail on wide screens
 * and an extended FAB. Both render around the existing root stack.
 */
export function AndroidNavigationScaffold(
  props: AndroidNavigationProps & { readonly children: ReactNode },
) {
  const floatingTabs = useAndroidFloatingTabs();
  const { width } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const layout = resolveAndroidNavigationLayout(width, floatingTabs ? "one-ui" : "material");
  const chrome = {
    activeId: props.activeId,
    onCompose: props.onCompose,
    onSelect: props.onSelect,
  };

  if (layout === "one-ui-floating") {
    return (
      <View className="flex-1">
        <View className="flex-1">{props.children}</View>
        <OneUiFloatingNavigation {...chrome} insets={insets} />
      </View>
    );
  }

  if (layout === "material-rail") {
    return (
      <View className="flex-1 flex-row">
        <MaterialNavigationRail {...chrome} insets={insets} />
        <View className="flex-1">
          {props.children}
          <View className="absolute right-4 bottom-4">
            <MaterialExtendedFab onPress={props.onCompose} />
          </View>
        </View>
      </View>
    );
  }

  return (
    <View className="flex-1">
      <View className="flex-1">
        {props.children}
        <View className="absolute right-4 bottom-4">
          <MaterialExtendedFab onPress={props.onCompose} />
        </View>
      </View>
      <MaterialBottomNavigation {...chrome} insets={insets} />
    </View>
  );
}
