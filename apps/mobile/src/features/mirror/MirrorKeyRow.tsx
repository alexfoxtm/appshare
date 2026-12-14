/**
 * The compact Mirror key row: Esc, Tab, the four arrows and Return.
 *
 * It is a shortcut into the HID key path the hardware keyboard already uses
 * (`MirrorHID` / `MirrorHid`), drawn inside the Display card's existing
 * surface - never a floating bar of its own. Each key keeps the 44 pt / 48 dp
 * target and an accessible name; the row only draws while a live control
 * grant exists, and a disabled row refuses every press. Pressing a key never
 * asks the Mac for control; the session's send path re-validates the grant.
 */

import { useGT } from "gt-react-native";
import { Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { MIRROR_KEY_ROW, type MirrorKeyName } from "./mirrorKeys.ts";

/** The same target rule as the capsule's chips: 44 pt iOS, 48 dp Android. */
const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** The short face of each key; the accessible name stays the full word. */
const GLYPHS: Record<MirrorKeyName, string> = {
  escape: "esc",
  tab: "tab",
  left: "←",
  down: "↓",
  up: "↑",
  right: "→",
  return: "⏎",
};

export function MirrorKeyRow(props: {
  /** A share action, teardown or control stop is in flight: every key refuses. */
  readonly disabled: boolean;
  /** The exact HID usage of the pressed key. */
  readonly onPress: (usage: number) => void;
}) {
  const gt = useGT();
  const labels: Record<MirrorKeyName, string> = {
    escape: gt`Escape key`,
    tab: gt`Tab key`,
    left: gt`Arrow left key`,
    down: gt`Arrow down key`,
    up: gt`Arrow up key`,
    right: gt`Arrow right key`,
    return: gt`Return key`,
  };
  return (
    <View
      accessibilityRole="toolbar"
      accessibilityLabel={gt`Key row`}
      className="flex-row flex-wrap items-center gap-[8px]"
    >
      {MIRROR_KEY_ROW.map((entry) => (
        <Pressable
          key={entry.name}
          accessibilityRole="button"
          accessibilityLabel={labels[entry.name]}
          accessibilityState={{ disabled: props.disabled }}
          disabled={props.disabled}
          onPress={() => props.onPress(entry.usage)}
          className={[
            "shrink-0 items-center justify-center rounded-[12px] bg-[#26272B] px-[12px]",
            HIT_TARGET,
            props.disabled ? "opacity-[0.38]" : "active:opacity-70",
          ].join(" ")}
        >
          <AppText numberOfLines={1} className="text-[14px] font-t3-medium text-secondary-foreground">
            {GLYPHS[entry.name]}
          </AppText>
        </Pressable>
      ))}
    </View>
  );
}
