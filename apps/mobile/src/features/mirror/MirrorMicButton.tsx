/**
 * The session's microphone button: one round mic icon in the floating
 * controls, the same on a narrow phone and a wide one. It carries no text;
 * its accessibility label is the state. The stage places it and
 * MicrophoneControl owns the state and the wire command.
 */

import { useGT } from "gt-react-native";
import { Platform, Pressable, View } from "react-native";

import { SymbolView } from "../../components/ui/AppSymbol";
import { microphoneDisabled, microphoneOn, type MicrophoneState } from "./MicrophoneControl.ts";

/** The same target rule as the chrome's chips: 44 pt iOS, 48 dp Android. */
const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";
const ROUND_SIZE = "size-11 android:size-12";

/** Neon spec §6.1: chrome icon optical size, 22 dp Android and 18 pt iOS. */
const ICON_SIZE = Platform.OS === "android" ? 22 : 18;

const android = Platform.OS === "android";

/** The on state is the chrome's active fill: M3 primary Android, iOS blue. */
const ACTIVE_FILL = Platform.OS === "ios" ? "bg-[#0A84FF]" : "bg-primary";
/** The rest state rides the chrome's tonal circle, Material on Android. */
const REST_FILL = android ? "bg-card" : "bg-[#222326]";
const GLYPH_TINT = android ? "accent-foreground" : "accent-[#F5F5F5]";
const DISABLED_GLYPH_TINT = android ? "accent-foreground-muted" : "accent-[#F5F5F5]";
/** See MirrorChromeSurface: the 0.38 wash cannot hold 3:1, so Android disables by tone. */
const DISABLED_WASH = android ? "" : "opacity-[0.38]";

export function MirrorMicButton(props: {
  readonly state: MicrophoneState;
  /** The stage sends the command and feeds the Mac's answer back. */
  readonly onPress: () => void;
}) {
  const gt = useGT();
  const on = microphoneOn(props.state);
  const disabled = microphoneDisabled(props.state);
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={on ? gt`Microphone on` : gt`Microphone`}
      accessibilityState={{ disabled, selected: on }}
      disabled={disabled}
      onPress={props.onPress}
      className={[
        HIT_TARGET,
        ROUND_SIZE,
        "items-center justify-center rounded-full",
        on ? ACTIVE_FILL : REST_FILL,
        disabled ? DISABLED_WASH : "active:opacity-70",
      ].join(" ")}
    >
      <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
        <SymbolView
          name="mic"
          size={ICON_SIZE}
          tintColorClassName={
            on ? "accent-primary-foreground" : disabled ? DISABLED_GLYPH_TINT : GLYPH_TINT
          }
        />
      </View>
    </Pressable>
  );
}
