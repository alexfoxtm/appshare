/**
 * The Mirror session controls as the system's own navigation bar, for windows where UIKit
 * stands its bars on one edge (the iPhone Duo). UIKit places, spaces and folds the items:
 * Disconnect leads at the top, the session actions follow, and More is last, so the
 * system's overflow grows from the bottom.
 */

import { useGT } from "gt-react-native";

import { Toolbar } from "../../components/ui/Toolbar";
import { NativeStackScreenOptions } from "../../native/StackHeader";
import { microphoneDisabled, microphoneOn } from "./MicrophoneControl.ts";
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
    "displayDisabled" | "onOpenDisplay" | "onDisconnect" | "onHelp" | "onOverflow" | "microphone"
  > & {
    /** False hides the bar: the stage then draws no session controls at all. */
    readonly shown: boolean;
    readonly keyboard: MirrorKeyboardControl | null;
    readonly inputMode: MirrorInputModeToggle | null;
  },
) {
  const gt = useGT();
  const { keyboard, inputMode, microphone } = props;
  const trackpad = inputMode?.mode === "touchpad";
  const micOn = microphone ? microphoneOn(microphone.state) : false;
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
          <Toolbar placement="left">
            <Toolbar.Button
              icon="xmark"
              accessibilityLabel={gt`Disconnect`}
              onPress={props.onDisconnect}
              visibilityPriority="high"
            />
          </Toolbar>
          <Toolbar placement="right">
            <Toolbar.Button
              icon="desktopcomputer"
              accessibilityLabel={gt`Open display options`}
              disabled={props.displayDisabled}
              onPress={props.onOpenDisplay}
              visibilityPriority="high"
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
                disabled={keyboard.disabled}
                onPress={keyboard.onToggle}
                visibilityPriority="high"
              />
            ) : null}
            {inputMode ? (
              <Toolbar.Button
                icon={trackpad ? "computermouse" : "hand.point.up.left"}
                accessibilityLabel={trackpad ? gt`Switch to Direct Touch` : gt`Switch to Trackpad`}
                disabled={inputMode.disabled}
                onPress={() => inputMode.onSelect(trackpad ? "directTouch" : "touchpad")}
                {...(trackpad ? { variant: "prominent" as const, tintColor: ON_TINT } : {})}
              />
            ) : null}
            {microphone ? (
              <Toolbar.Button
                icon={micOn ? "mic.fill" : "mic"}
                accessibilityLabel={micOn ? gt`Microphone on` : gt`Microphone`}
                disabled={microphoneDisabled(microphone.state)}
                onPress={microphone.onPress}
                {...(micOn ? { variant: "prominent" as const, tintColor: ON_TINT } : {})}
              />
            ) : null}
            <Toolbar.Button
              icon="questionmark.bubble"
              accessibilityLabel={gt`Gestures and help`}
              onPress={props.onHelp}
              visibilityPriority="low"
            />
            <Toolbar.Button
              icon="ellipsis"
              accessibilityLabel={gt`More options`}
              onPress={props.onOverflow}
            />
          </Toolbar>
        </>
      ) : null}
    </>
  );
}
