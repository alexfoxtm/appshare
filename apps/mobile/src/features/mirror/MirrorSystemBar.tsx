/**
 * The Mirror session controls as the system's own navigation bar, for windows where UIKit
 * stands its bars on one edge (the iPhone Duo). UIKit places, spaces and folds the items:
 * Close leads at the top, then Display, Keyboard, Input mode, and More is last, so the
 * system's overflow grows from the bottom. Help lives in More, never a second bar glyph.
 */

import { useGT } from "gt-react-native";

import { Toolbar } from "../../components/ui/Toolbar";
import { NativeStackScreenOptions } from "../../native/StackHeader";
import type {
  MirrorChromeActions,
  MirrorInputModeToggle,
  MirrorKeyboardControl,
} from "./MirrorChromeSurface";

/** White glyphs on the always-dark stage; a toggle that is on fills with the iOS blue. */
const BAR_TINT = "#FFFFFF";
const ON_TINT = "#0A84FF";

export function MirrorSystemBar(
  props: Pick<
    MirrorChromeActions,
    "displayDisabled" | "onOpenDisplay" | "onDisconnect" | "onOverflow"
  > & {
    /** False hides the bar: the stage then draws no session controls at all. */
    readonly shown: boolean;
    /**
     * A sheet opened from the bar owns the screen: every bar item refuses, so
     * a tap on the bar can never act behind it.
     */
    readonly inert?: boolean;
    readonly keyboard: MirrorKeyboardControl | null;
    readonly inputMode: MirrorInputModeToggle | null;
  },
) {
  const gt = useGT();
  const { keyboard, inputMode } = props;
  const trackpad = inputMode?.mode === "touchpad";
  const inert = props.inert === true;
  return (
    <>
      <NativeStackScreenOptions
        options={{
          headerShown: props.shown,
          headerTransparent: true,
          headerShadowVisible: false,
          headerBackVisible: false,
          headerTintColor: BAR_TINT,
          title: "",
        }}
      />
      {props.shown ? (
        <>
          {/* One trailing group, centred by the system's own flexible space:
              the rail sits in the middle of the safe area instead of hanging
              from the status pill, and no offset is hard-coded. */}
          <Toolbar placement="right">
            <Toolbar.Spacer flexible />
            <Toolbar.Button
              icon="xmark"
              accessibilityLabel={gt`Disconnect`}
              onPress={props.onDisconnect}
              disabled={inert}
              visibilityPriority="high"
            />
            <Toolbar.Button
              icon="desktopcomputer"
              accessibilityLabel={gt`Open display options`}
              disabled={props.displayDisabled || inert}
              onPress={props.onOpenDisplay}
            />
            {keyboard ? (
              <Toolbar.Button
                icon={keyboard.checked ? "keyboard.chevron.compact.down" : "keyboard"}
                accessibilityLabel={
                  keyboard.keysOnly === true
                    ? gt`Close keys`
                    : keyboard.checked
                      ? gt`Hide keyboard`
                      : gt`Show keyboard`
                }
                disabled={keyboard.disabled || inert}
                onPress={keyboard.onToggle}
                visibilityPriority="high"
              />
            ) : null}
            {inputMode ? (
              <Toolbar.Button
                icon={trackpad ? "computermouse" : "hand.point.up.left"}
                accessibilityLabel={trackpad ? gt`Switch to Direct Touch` : gt`Switch to Trackpad`}
                disabled={inputMode.disabled || inert}
                onPress={() => inputMode.onSelect(trackpad ? "directTouch" : "touchpad")}
                {...(trackpad ? { variant: "prominent" as const, tintColor: ON_TINT } : {})}
              />
            ) : null}
            <Toolbar.Button
              icon="ellipsis"
              accessibilityLabel={gt`More options`}
              onPress={props.onOverflow}
              disabled={inert}
            />
            <Toolbar.Spacer flexible />
          </Toolbar>
        </>
      ) : null}
    </>
  );
}
