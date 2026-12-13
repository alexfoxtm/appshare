/**
 * The remote-control consent bar for the Mirror stage: Request, waiting with
 * Cancel, or the active keyboard toggle and Stop.
 *
 * It draws only what `useMirrorSession` derives from the Mac's own `Sources`
 * consent. A resolved request is never shown as a grant, and no state here
 * enables input by itself: the native surface stays the only input owner.
 *
 * Placement is the stage's: one compact centred row above the control
 * capsule, inside the picture overlay, so zoom and Fit keep the capsule's
 * row. At accessibility type sizes the row wraps instead of clipping, and
 * every action keeps a native-sized target.
 */

import { useGT } from "gt-react-native";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { Pressable, View } from "react-native";

import { AppActivityIndicator } from "../../components/ui/AppActivityIndicator";
import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { cn } from "../../lib/cn";
import { newCapsuleHoldOwner, type ChromeHoldOwner } from "./mirrorChromePolicy";
import type { MirrorControlSnapshot } from "./useMirrorSession";

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

type ActionTone = "primary" | "quiet" | "danger";

const TONE_CLASSES: Record<ActionTone, { readonly container: string; readonly label: string }> = {
  primary: { container: "bg-primary", label: "text-primary-foreground" },
  quiet: { container: "border border-secondary-border", label: "text-secondary-foreground" },
  danger: { container: "bg-danger", label: "text-danger-foreground" },
};

function ControlAction(props: {
  readonly label: string;
  readonly hint?: string;
  readonly icon?: AppSymbolName;
  readonly tone: ActionTone;
  readonly selected?: boolean;
  readonly disabled?: boolean;
  readonly onPress: () => void;
  readonly onFocus?: () => void;
  readonly onBlur?: () => void;
}) {
  const live = useRef(false);
  const blur = useRef(props.onBlur);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- release this target's focus even when native skips blur at removal
  useLayoutEffect(() => {
    live.current = true;
    return () => {
      live.current = false;
      blur.current?.();
    };
  }, []);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keep the native callback current without ending a surviving Cancel target
  useLayoutEffect(() => {
    blur.current = props.onBlur;
  }, [props.onBlur]);
  const tone =
    props.selected === true && props.tone === "quiet"
      ? { container: "bg-secondary-foreground/12", label: "text-secondary-foreground" }
      : TONE_CLASSES[props.tone];
  return (
    <Pressable
      accessibilityRole={props.selected === undefined ? "button" : "switch"}
      accessibilityLabel={props.label}
      accessibilityHint={props.hint}
      accessibilityState={
        props.selected === undefined
          ? { disabled: props.disabled === true }
          : { checked: props.selected, disabled: props.disabled === true }
      }
      disabled={props.disabled}
      onPress={() => {
        if (live.current && !props.disabled) props.onPress();
      }}
      onFocus={() => {
        if (live.current) props.onFocus?.();
      }}
      onBlur={() => {
        if (live.current) props.onBlur?.();
      }}
      className={cn(
        "shrink-0 flex-row items-center justify-center gap-1.5 rounded-full px-4",
        HIT_TARGET,
        tone.container,
        props.disabled === true ? "opacity-60" : "active:opacity-70",
      )}
    >
      {props.icon === undefined ? null : (
        <SymbolView
          name={props.icon}
          size={18}
          tintColorClassName={tone.label.replace("text-", "accent-")}
        />
      )}
      <AppText className={cn("text-sm font-t3-medium", tone.label)}>{props.label}</AppText>
    </Pressable>
  );
}

export function MirrorControlBar(props: {
  readonly control: MirrorControlSnapshot;
  readonly visible: () => boolean;
  /** Safe error line from a refused ask or stop; the stage shows it. */
  readonly onNotice?: ((message: string) => void) | undefined;
  /**
   * The stage's chrome holds, owned like the capsule's: hardware-keyboard
   * focus keeps the chrome up, and a retired bar releases only its own hold.
   */
  readonly chrome?: {
    readonly hold: (key: "focus", on: boolean, owner?: ChromeHoldOwner) => void;
  };
}) {
  const gt = useGT();
  const { control } = props;
  const mounted = useRef(false);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- reject dispatch from a retired native press target
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  /** This bar mount's identity; a retired bar never releases its successor. */
  const [holdOwner] = useState(newCapsuleHoldOwner);
  const focusedActions = useRef(new Set<string>());
  const chromeRef = useRef(props.chrome);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- unmount cleanup must call the current hold setter, not this render's
  useEffect(() => {
    chromeRef.current = props.chrome;
  }, [props.chrome]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the unmount cleanup releases only the hold this bar owns
  useEffect(
    () => () => {
      if (focusedActions.current.size === 0) return;
      focusedActions.current.clear();
      chromeRef.current?.hold("focus", false, holdOwner);
    },
    [holdOwner],
  );
  // A phase change replaces the actions; a focused one that unmounts never
  // blurs, so its hold is released here instead of pinning the chrome. An
  // action that survives the change (Cancel while the ask advances) keeps it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a replaced action set releases its focus hold
  useEffect(() => {
    if (focusedActions.current.size === 0) return;
    const live = new Set(
      control.phase === "available"
        ? ["request"]
        : control.phase === "requesting" || control.phase === "pending"
          ? ["cancel"]
          : control.phase === "active"
            ? ["keyboard", "stop"]
            : [],
    );
    let released = false;
    for (const id of [...focusedActions.current]) {
      if (live.has(id)) continue;
      focusedActions.current.delete(id);
      released = true;
    }
    if (released && focusedActions.current.size === 0) {
      chromeRef.current?.hold("focus", false, holdOwner);
    }
  }, [control.phase, holdOwner]);
  const actionFocus = (id: string) => ({
    onFocus: () => {
      if (!mounted.current || !props.visible()) return;
      focusedActions.current.add(id);
      chromeRef.current?.hold("focus", true, holdOwner);
    },
    onBlur: () => {
      focusedActions.current.delete(id);
      if (focusedActions.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
    },
  });
  if (control.phase === "unavailable") return null;
  const act = (run: () => Promise<string | null>) => {
    if (!mounted.current || !props.visible()) return;
    void run().then((message) => {
      if (message !== null && mounted.current && props.visible()) props.onNotice?.(message);
    });
  };
  return (
    <View
      accessibilityRole="toolbar"
      accessibilityLabel={gt`Remote control`}
      className="max-w-[560px] flex-row flex-wrap items-center justify-center gap-2 rounded-2xl border border-secondary-border bg-secondary px-3 py-2"
    >
      {control.phase === "available" ? (
        <>
          <View className="flex-row items-center gap-1.5 px-1">
            <SymbolView name="eye" size={16} tintColorClassName="accent-secondary-foreground" />
            <AppText className="text-sm font-t3-medium text-secondary-foreground">
              {gt`View only`}
            </AppText>
          </View>
          <ControlAction
            label={gt`Request control`}
            hint={gt`Asks the Mac for mouse and keyboard control`}
            tone="primary"
            onPress={() => act(control.request)}
            {...actionFocus("request")}
          />
        </>
      ) : null}

      {control.phase === "requesting" || control.phase === "pending" ? (
        <>
          <AppActivityIndicator
            size="small"
            accessibilityLabel={gt`Waiting for the Mac`}
            colorClassName="accent-secondary-foreground"
          />
          <AppText
            accessibilityLiveRegion="polite"
            className="text-sm font-t3-medium text-secondary-foreground"
          >
            {control.phase === "requesting"
              ? gt`Asking the Mac for control…`
              : gt`Waiting for approval on the Mac…`}
          </AppText>
          <ControlAction
            label={gt`Cancel`}
            tone="quiet"
            onPress={() => act(control.stop)}
            {...actionFocus("cancel")}
          />
        </>
      ) : null}

      {control.phase === "stopping" ? (
        <AppText
          accessibilityLiveRegion="polite"
          className="text-sm font-t3-medium text-secondary-foreground"
        >
          {gt`Stopping control…`}
        </AppText>
      ) : null}

      {control.phase === "active" ? (
        <>
          <View className="flex-row items-center gap-1.5 px-1">
            <SymbolView name="circle.fill" size={10} tintColorClassName="accent-primary-text" />
            <AppText className="text-sm font-t3-medium text-secondary-foreground">
              {gt`Control on`}
            </AppText>
          </View>
          <ControlAction
            label={gt`Keyboard`}
            icon={
              control.keyboardVisible
                ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
                : { ios: "keyboard", android: "keyboard" }
            }
            tone="quiet"
            selected={control.keyboardVisible}
            disabled={!control.canToggleKeyboard}
            onPress={() => act(control.toggleKeyboard)}
            {...actionFocus("keyboard")}
          />
          <ControlAction
            label={gt`Stop control`}
            hint={gt`Stops remote control and keeps the view`}
            tone="danger"
            onPress={() => act(control.stop)}
            {...actionFocus("stop")}
          />
        </>
      ) : null}
    </View>
  );
}
