/**
 * The Mirror session controls on the Duo's one shared rail: Close leads at the
 * top, then the one Share Source control, the input mode, and Keyboard and
 * More at the foot. Share Source's glyph and name state the active mode -
 * a Mac display, the matched display, or one app window - so the mode is
 * readable without opening it. Help lives in More, never a second rail glyph.
 */

import { useGT } from "gt-react-native";

import { DuoRail, type DuoRailMenuAction } from "../../components/ui/DuoRail";
import { NativeStackScreenOptions } from "../../native/StackHeader";
import {
  shareSourceIcon,
  type MirrorChromeActions,
  type MirrorInputModeToggle,
  type MirrorKeyboardControl,
  type MirrorShareSource,
} from "./MirrorChromeSurface";

export type { MirrorShareSource };

/** White glyphs on the always-dark stage; a toggle that is on fills with the iOS blue. */
const BAR_TINT = "#FFFFFF";
const ON_TINT = "#0A84FF";

export function MirrorSystemBar(
  props: Pick<
    MirrorChromeActions,
    "displayDisabled" | "onOpenDisplay" | "onDisconnect" | "shareSource"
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
  const menu = props.menu ?? [];
  // The stage sends the active source; a direct mount falls back to the
  // window note in the menu, then to a plain Mac display.
  const source: MirrorShareSource =
    props.shareSource ?? (menu.some((row) => row.key === "window-note") ? "window" : "screen");
  const shareLabel =
    source === "window"
      ? gt`Open display options, App Window`
      : source === "match"
        ? gt`Open display options, Matched Display`
        : gt`Open display options`;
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
              icon: shareSourceIcon(source),
              label: shareLabel,
              onPress: act(props.onOpenDisplay),
              disabled: props.displayDisabled || inert,
            },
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
            menu.length === 0
              ? null
              : {
                  type: "menu",
                  icon: "ellipsis",
                  label: gt`More options`,
                  // Untitled on purpose: the overflow must not add a second
                  // "More actions" level inside its own ⋯ menu.
                  disabled: inert,
                  actions: menu.map(railAction),
                }
          }
        />
      ) : null}
    </>
  );
}
