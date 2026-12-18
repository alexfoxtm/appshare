/**
 * The Mirror session controls as the system's own navigation bar, for windows where UIKit
 * stands its bars on one edge (the iPhone Duo). UIKit places, sizes, spaces and folds the
 * items: Close leads at the top, Display, Trackpad and Keyboard follow, and More is last,
 * so the system's overflow grows from the bottom. Help lives in More.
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

/** One tint for every item on the always-dark stage; a toggle that is on uses UIKit's selected look. */
const BAR_TINT = "#FFFFFF";

export function MirrorSystemBar(
  props: Pick<
    MirrorChromeActions,
    "displayDisabled" | "onOpenDisplay" | "onDisconnect" | "onOverflow" | "microphone"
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
              icon="display"
              accessibilityLabel={gt`Open display options`}
              disabled={props.displayDisabled}
              onPress={props.onOpenDisplay}
              visibilityPriority="high"
            />
            {inputMode ? (
              <Toolbar.Button
                icon="cursorarrow.rays"
                accessibilityLabel={gt`Trackpad`}
                selected={trackpad}
                disabled={inputMode.disabled}
                onPress={() => inputMode.onSelect(trackpad ? "directTouch" : "touchpad")}
                visibilityPriority="high"
              />
            ) : null}
            {keyboard ? (
              <Toolbar.Button
                icon="keyboard"
                accessibilityLabel={
                  keyboard.keysOnly === true
                    ? gt`Close keys`
                    : keyboard.checked
                      ? gt`Hide keyboard`
                      : gt`Show keyboard`
                }
                selected={keyboard.checked}
                disabled={keyboard.disabled}
                onPress={keyboard.onToggle}
                visibilityPriority="high"
              />
            ) : null}
            {microphone ? (
              <Toolbar.Button
                icon="mic"
                accessibilityLabel={
                  microphoneOn(microphone.state) ? gt`Microphone on` : gt`Microphone`
                }
                selected={microphoneOn(microphone.state)}
                disabled={microphoneDisabled(microphone.state)}
                onPress={microphone.onPress}
              />
            ) : null}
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
