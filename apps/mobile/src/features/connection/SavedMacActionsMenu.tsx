import { useGT } from "gt-react-native";
import { useEffect, useRef, type ComponentRef } from "react";
import {
  AccessibilityInfo,
  BackHandler,
  findNodeHandle,
  Pressable,
  ScrollView,
  useWindowDimensions,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AppText as Text } from "../../components/ui/AppText";
import { OverlayPortal } from "../../components/ui/OverlayPortal";
import type { SavedMacsPalette } from "./savedMacs";

/** One labelled action in a saved Mac's menu; the same callbacks the row uses. */
export type SavedMacMenuAction = {
  readonly id: string;
  readonly label: string;
  readonly destructive?: boolean;
  readonly run: () => void;
};

/**
 * The row's actions as a menu, for the inputs a swipe cannot serve: long press
 * on touch or a pointer, and a screen reader's custom action. Rows are ordinary
 * buttons, so a switch, voice control or a screen reader reaches each one once
 * the menu is open. The last row is always Cancel.
 */
export function SavedMacActionsMenu(props: {
  readonly label: string;
  readonly actions: readonly SavedMacMenuAction[];
  readonly palette: SavedMacsPalette;
  readonly onClose: () => void;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const { height } = useWindowDimensions();
  const title = useRef<ComponentRef<typeof View> | null>(null);
  const close = props.onClose;

  // Focus lands on the menu itself, so the first thing spoken is what it is
  // and which Mac it belongs to, not the row behind it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- moves native accessibility focus into the menu once it mounts
  useEffect(() => {
    const node = title.current;
    if (!node || typeof findNodeHandle !== "function") return;
    const tag = findNodeHandle(node);
    if (typeof tag === "number" && typeof AccessibilityInfo.setAccessibilityFocus === "function") {
      AccessibilityInfo.setAccessibilityFocus(tag);
    }
  }, []);

  // Android Back closes the menu instead of leaving the screen under it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- subscribes to the platform Back handler while the menu is open
  useEffect(() => {
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      close();
      return true;
    });
    return () => subscription.remove();
  });

  const rowStyle = ({ pressed }: { readonly pressed: boolean }) => ({
    minHeight: 48,
    justifyContent: "center" as const,
    paddingHorizontal: 16,
    paddingVertical: 10,
    borderTopWidth: 1,
    borderTopColor: props.palette.hairline,
    backgroundColor: pressed ? "rgba(127, 127, 127, 0.16)" : undefined,
  });

  return (
    <OverlayPortal>
      <View pointerEvents="box-none" style={{ position: "absolute", inset: 0 }}>
        <Pressable
          accessibilityLabel={gt`Close`}
          accessibilityRole="button"
          onPress={close}
          style={{ position: "absolute", inset: 0, backgroundColor: "rgba(0, 0, 0, 0.45)" }}
        />
        <View style={{ position: "absolute", left: 12, right: 12, bottom: 12 + insets.bottom }}>
          <View
            accessibilityRole="menu"
            accessibilityLabel={gt`More actions`}
            accessibilityViewIsModal
            onAccessibilityEscape={close}
            style={{
              borderRadius: 16,
              borderWidth: 1,
              borderColor: props.palette.hairline,
              backgroundColor: props.palette.background,
              overflow: "hidden",
            }}
          >
            <View
              ref={title}
              accessible
              accessibilityRole="header"
              accessibilityLabel={gt`More actions` + " · " + props.label}
              style={{ paddingHorizontal: 16, paddingVertical: 12 }}
            >
              <Text
                numberOfLines={2}
                style={{ fontSize: 16, fontWeight: "600", color: props.palette.foreground }}
              >
                {props.label}
              </Text>
            </View>
            <ScrollView bounces={false} style={{ maxHeight: Math.max(144, height * 0.6) }}>
              {props.actions.map((action) => (
                <Pressable
                  key={action.id}
                  accessibilityRole="button"
                  accessibilityLabel={action.label}
                  onPress={() => {
                    close();
                    action.run();
                  }}
                  style={rowStyle}
                >
                  <Text
                    style={{
                      fontSize: 16,
                      color: action.destructive ? "#E5484D" : props.palette.foreground,
                    }}
                  >
                    {action.label}
                  </Text>
                </Pressable>
              ))}
            </ScrollView>
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={gt`Cancel`}
              onPress={close}
              style={rowStyle}
            >
              <Text style={{ fontSize: 16, color: props.palette.muted }}>{gt`Cancel`}</Text>
            </Pressable>
          </View>
        </View>
      </View>
    </OverlayPortal>
  );
}
