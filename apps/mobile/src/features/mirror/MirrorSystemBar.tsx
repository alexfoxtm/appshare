/**
 * The Mirror session controls on the Duo's one shared rail: Close leads at the
 * top, then Display and Match, the input mode, and Keyboard and More at the
 * foot. Match joins Display only while the Mac's aspect differs from the
 * picture area's. Help lives in More, never a second rail glyph.
 */

import { useGT } from "gt-react-native";

import { DuoRail, type DuoRailMenuAction } from "../../components/ui/DuoRail";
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
  props: Pick<MirrorChromeActions, "displayDisabled" | "onOpenDisplay" | "onDisconnect"> & {
    /** False hides the bar: the stage then draws no session controls at all. */
    readonly shown: boolean;
    /**
     * A sheet opened from the bar owns the screen: every bar item refuses, so
     * a tap on the bar can never act behind it.
     */
    readonly inert?: boolean;
    readonly keyboard: MirrorKeyboardControl | null;
    readonly inputMode: MirrorInputModeToggle | null;
    /**
     * Match the Mac's display to this device, offered on the stage only when
     * the Mac's aspect differs from the picture area's by more than 10%.
     */
    readonly match?: { readonly onPress: () => void } | null;
    /** The ⋯ rows, already resolved by the stage. */
    readonly menu?: ReadonlyArray<DuoRailMenuAction>;
    /** Every rail press restarts the rail's idle wait. */
    readonly onInteract?: () => void;
  },
) {
  const gt = useGT();
  const { keyboard, inputMode } = props;
  const trackpad = inputMode?.mode === "touchpad";
  const inert = props.inert === true;
  const act = (run: () => void) => () => {
    props.onInteract?.();
    run();
  };
  // A menu row is a rail press too: restart the wait, then run the row.
  const railAction = (action: DuoRailMenuAction): DuoRailMenuAction => {
    if (action.actions) return { ...action, actions: action.actions.map(railAction) };
    const run = action.onPress;
    return run === undefined ? action : { ...action, onPress: act(run) };
  };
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
        <DuoRail
          close={{
            icon: "xmark",
            label: gt`Disconnect`,
            onPress: act(props.onDisconnect),
            disabled: inert,
            visibilityPriority: "high",
          }}
          actions={[
            {
              icon: "desktopcomputer",
              label: gt`Open display options`,
              onPress: act(props.onOpenDisplay),
              disabled: props.displayDisabled || inert,
            },
            props.match
              ? {
                  icon: "iphone",
                  label: gt`Match this device`,
                  onPress: act(props.match.onPress),
                  disabled: inert,
                }
              : null,
            inputMode
              ? {
                  icon: trackpad ? "computermouse" : "hand.point.up.left",
                  label: trackpad ? gt`Switch to Direct Touch` : gt`Switch to Trackpad`,
                  onPress: act(() => inputMode.onSelect(trackpad ? "directTouch" : "touchpad")),
                  disabled: inputMode.disabled || inert,
                  ...(trackpad ? { variant: "prominent" as const, tintColor: ON_TINT } : {}),
                }
              : null,
          ]}
          keyboard={
            keyboard
              ? {
                  icon: keyboard.checked ? "keyboard.chevron.compact.down" : "keyboard",
                  label:
                    keyboard.keysOnly === true
                      ? gt`Close keys`
                      : keyboard.checked
                        ? gt`Hide keyboard`
                        : gt`Show keyboard`,
                  onPress: act(keyboard.onToggle),
                  disabled: keyboard.disabled || inert,
                  visibilityPriority: "high",
                }
              : null
          }
          more={
            (props.menu ?? []).length === 0
              ? null
              : {
                  type: "menu",
                  icon: "ellipsis",
                  label: gt`More options`,
                  title: gt`More actions`,
                  disabled: inert,
                  actions: (props.menu ?? []).map(railAction),
                }
          }
        />
      ) : null}
    </>
  );
}
