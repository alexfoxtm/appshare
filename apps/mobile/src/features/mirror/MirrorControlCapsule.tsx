/**
 * The floating (or deck-docked) control capsule: Display, Spaces, Fit, Disconnect.
 *
 * Ferry-inspired placement (one centred pill over the full picture, with
 * Disconnect on the bar), AppShare look (glass/tonal capsule, text chips).
 * No shapes, icons or colours are borrowed from either reference app.
 *
 * Round 2 notes: the root no longer centres itself — the stage positions the
 * wrapper inside the actual side rectangle (book) or deck, so the capsule
 * cannot cover the hinge. Fit takes the contract label ("Fit screen" /
 * "Fit window", hint "Shows the whole picture"). While an action is in
 * flight the controls disable so a second tap cannot stack a stale command.
 *
 * Spaces (round 1/3, ownership in round 2) is an optional shortcut to the
 * display sheet's desktop row. The stage passes it only when this pane's own
 * width proves it fits beside the other controls and a real native
 * capability, a multi-desktop offer, an opaque ownership identity and a
 * receiver exist; the sheet keeps Spaces everywhere. Keyboard and the
 * input-mode switch are optional too: the stage passes Keyboard only while
 * remote control is active, and input mode only while a full-display grant
 * is live and this build implements the native call. The capsule never
 * fakes a control the module or the grant does not offer.
 *
 * Round 3 face: the capsule is at least `MIRROR_CAPSULE_HEIGHT` tall and grows
 * with its content, wrapping chips to a second row before any label clips at
 * accessibility type sizes. The Display chip shows the shared name from
 * trusted session state on phones too, as much of it as the capsule's actual
 * width allows beside the chips this row shows (`capsuleIdentity`), and the
 * tucked handle labels the restore action on an opaque token
 * surface instead of a bare bar that vanishes over a white window.
 */

import { useGT } from "gt-react-native";
import { AccessibilityInfo, Platform, Pressable, View } from "react-native";
import { useEffect, useRef, useState } from "react";
import type { ElementRef, ReactNode, Ref } from "react";

import type { MirrorInputMode } from "../../../modules/appshare-mirror/src/index.ts";
import { MOBILE_MOTION, MOBILE_SHAPE } from "../../lib/designTokens";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import * as Dialog from "../../components/ui/Dialog";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import { capsuleIdentity } from "./mirrorCapsuleModel.ts";
import { newCapsuleHoldOwner, type ChromeHoldOwner } from "./mirrorChromePolicy.ts";
import { disconnectConfirmation } from "./mirrorCopy";
import { nextInputMode } from "./mirrorInputMode.ts";
import type { DisconnectName } from "./useMirrorDisconnectName";
import type { MirrorActionToken } from "./useMirrorSession";

/**
 * Nominal capsule height, used by the stage as the popover anchor until the
 * capsule reports its laid-out height. The capsule itself is `minHeight`: at
 * accessibility type sizes it grows past this instead of clipping labels.
 */
export const MIRROR_CAPSULE_HEIGHT = 56;
/** Docked top padding inside the deck; the popover accounts the same pad. */
export const MIRROR_DOCKED_TOP_PAD = 12;

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

const IOS_MATERIAL_PREFERENCES = [
  {
    event: "reduceTransparencyChanged",
    read: () => AccessibilityInfo.isReduceTransparencyEnabled(),
  },
  {
    // UIKit exposes Increase Contrast under the Darker System Colors name.
    event: "darkerSystemColorsChanged",
    read: () => AccessibilityInfo.isDarkerSystemColorsEnabled(),
  },
] as const;

const ANDROID_MATERIAL_PREFERENCES = [
  {
    event: "highTextContrastChanged",
    read: () => AccessibilityInfo.isHighTextContrastEnabled(),
  },
] as const;

function useOpaqueMirrorCapsule() {
  const [opaque, setOpaque] = useState(true);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mirror the platform accessibility preferences while the capsule is mounted
  useEffect(() => {
    const preferences =
      Platform.OS === "ios"
        ? IOS_MATERIAL_PREFERENCES
        : Platform.OS === "android"
          ? ANDROID_MATERIAL_PREFERENCES
          : [];
    let active = true;
    // A missing or pending native value keeps the backing opaque.
    const needsOpaque = preferences.map(() => true);
    const subscriptions = preferences.map(({ event, read }, index) => {
      let receivedChange = false;
      const update = (enabled: boolean) => {
        if (!active) return;
        needsOpaque[index] = enabled !== false;
        setOpaque(needsOpaque.some(Boolean));
      };

      try {
        const subscription = AccessibilityInfo.addEventListener(event, (enabled) => {
          receivedChange = true;
          update(enabled);
        });
        // A change delivered while the initial read is pending is newer.
        void Promise.resolve()
          .then(read)
          .then(
            (enabled) => {
              if (!receivedChange) update(enabled);
            },
            () => {},
          );
        return subscription;
      } catch {
        return undefined;
      }
    });

    return () => {
      active = false;
      subscriptions.forEach((subscription) => subscription?.remove());
    };
  }, []);

  return opaque;
}

export function MirrorControlCapsule(props: {
  readonly displayName: string;
  readonly macName: DisconnectName | null;
  readonly fitAvailable: boolean;
  readonly fitLabel: string;
  readonly fitHint: string;
  /** Window font scale; the capsule model drops the name at AX1. */
  readonly fontScale: number;
  readonly maxWidth: number;
  readonly acting: boolean;
  /** Teardown runs in its own lane: a pending first frame never disables it. */
  readonly disconnecting: boolean;
  /**
   * Holds owned by the capsule: the open confirmation and hardware-keyboard
   * focus. The stage's tuck policy keeps the chrome visible while either is on
   * and starts a fresh wait when the last one releases. Each hold carries this
   * opening's or this capsule's owner so a stale release cannot clear it.
   */
  readonly chrome?: {
    readonly hold: (key: "confirm" | "focus", on: boolean, owner?: ChromeHoldOwner) => void;
  };
  /** Laid-out capsule height, for the stage's popover anchor. */
  readonly onHeight?: (height: number) => void;
  readonly displayButtonRef?: Ref<ElementRef<typeof Pressable>>;
  /**
   * Spaces shortcut, already gated by the stage on a real native capability,
   * a multi-desktop offer, an opaque ownership identity, a receiver and this
   * pane's width. Absent leaves the capsule as it was.
   */
  readonly spaces?: {
    readonly current: number;
    readonly count: number;
    readonly onOpen: () => void;
  };
  /**
   * Keyboard switch, present only while remote control is active. It folds
   * into this capsule's row instead of a separate floating bar.
   */
  readonly keyboard?: {
    readonly checked: boolean;
    readonly disabled: boolean;
    readonly onToggle: () => void;
  };
  /**
   * Input-mode switch, present only while a full-display control grant is
   * live. It paints the last native snapshot, never the ask: a pending change
   * disables the chip until native answers.
   */
  readonly inputMode?: {
    readonly mode: MirrorInputMode;
    readonly pending: boolean;
    readonly disabled: boolean;
    readonly onSelect: (mode: MirrorInputMode) => void;
  };
  /**
   * The stage's zoom controls, drawn inside this capsule instead of their own
   * row. When present it replaces the direct Fit chip; Fit stays one tap
   * inside the expanded options.
   */
  readonly zoomSlot?: ReactNode;
  /** Ownership captured when the confirmation opens, checked at confirm. */
  readonly captureToken: () => MirrorActionToken;
  readonly onOpenDisplay: () => void;
  readonly onFit: () => void;
  readonly onDisconnected: () => void;
  readonly onDisconnectError: (message: string) => void;
  readonly disconnect: (token: MirrorActionToken) => Promise<string | null>;
}) {
  const gt = useGT();
  const sizing = useAndroidControlSizing();
  const opaque = useOpaqueMirrorCapsule();
  const shareDisabled = props.acting || props.disconnecting;
  /** This capsule instance's identity; a retired capsule never releases it. */
  const [holdOwner] = useState(newCapsuleHoldOwner);
  /** Chips with hardware-keyboard focus; the hold lasts until the last blurs. */
  const focusedChips = useRef(new Set<string>());
  const chromeRef = useRef(props.chrome);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- unmount cleanup must call the current hold setter, not this render's
  useEffect(() => {
    chromeRef.current = props.chrome;
  }, [props.chrome]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the unmount cleanup releases only the hold this capsule owns
  useEffect(
    () => () => {
      // Only release a hold this capsule actually owned: an unconditional
      // release on auto-tuck's unmount would restart the timer and undo it,
      // and a retired capsule must not clear its successor's keyboard focus.
      if (focusedChips.current.size === 0) return;
      focusedChips.current.clear();
      chromeRef.current?.hold("focus", false, holdOwner);
    },
    [holdOwner],
  );
  const chipFocus = (id: string) => ({
    onFocus: () => {
      focusedChips.current.add(id);
      chromeRef.current?.hold("focus", true, holdOwner);
    },
    onBlur: () => {
      focusedChips.current.delete(id);
      if (focusedChips.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
    },
  });
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a removed focused chip may never blur; release its hold
  useEffect(() => {
    if (props.keyboard !== undefined) return;
    if (!focusedChips.current.delete("keyboard")) return;
    if (focusedChips.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
  }, [props.keyboard, holdOwner]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a removed focused chip may never blur; release its hold
  useEffect(() => {
    if (props.inputMode !== undefined) return;
    if (!focusedChips.current.delete("inputMode")) return;
    if (focusedChips.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
  }, [props.inputMode, holdOwner]);
  const identity = capsuleIdentity({
    width: props.maxWidth,
    fontScale: props.fontScale,
    name: props.displayName,
    fitAvailable: props.fitAvailable,
    spaces: props.spaces !== undefined,
    keyboard: props.keyboard !== undefined,
    inputMode: props.inputMode !== undefined,
    zoomToggle: props.zoomSlot !== undefined,
  });
  return (
    <View
      accessibilityRole="toolbar"
      accessibilityLabel="Mirror controls"
      onLayout={(event) => props.onHeight?.(event.nativeEvent.layout.height)}
      style={{
        borderRadius: MOBILE_SHAPE.glass,
        maxWidth: props.maxWidth,
        minHeight: MIRROR_CAPSULE_HEIGHT,
        overflow: "hidden",
      }}
      className="flex-row flex-wrap items-center justify-center gap-2 border border-transparent px-3 py-1"
    >
      {/* The backing can swap native views without remounting controls. Its inset covers the reserved border. */}
      <GlassSurface
        glassEffectStyle="regular"
        opaque={opaque}
        pointerEvents="none"
        accessibilityElementsHidden
        importantForAccessibility="no-hide-descendants"
        className="absolute -inset-px"
      >
        {null}
      </GlassSurface>
      <Pressable
        ref={props.displayButtonRef}
        accessibilityRole="button"
        accessibilityLabel={gt`${{ name: props.displayName }}. Open options`}
        onPress={props.onOpenDisplay}
        disabled={shareDisabled}
        {...chipFocus("display")}
        className={`flex-row shrink-0 items-center justify-center gap-1.5 rounded-full bg-secondary px-3 ${HIT_TARGET}`}
      >
        <SymbolView
          name="desktopcomputer"
          size={sizing.iconSize > 24 ? sizing.iconSize : 20}
          tintColorClassName="accent-secondary-foreground"
        />
        {identity.mode !== "icon" ? (
          <AppText
            numberOfLines={1}
            ellipsizeMode="middle"
            style={{ maxWidth: identity.nameMaxWidth }}
            className="shrink text-sm font-t3-medium text-secondary-foreground"
          >
            {props.displayName}
          </AppText>
        ) : null}
        <SymbolView
          name="chevron.down"
          size={14}
          tintColorClassName="accent-secondary-foreground"
        />
      </Pressable>

      {props.spaces ? (
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={`Spaces, desktop ${props.spaces.current} of ${props.spaces.count}`}
          accessibilityHint="Choose a desktop on the Mac"
          onPress={props.spaces.onOpen}
          disabled={shareDisabled}
          {...chipFocus("spaces")}
          className={`shrink-0 items-center justify-center rounded-full bg-secondary px-3 ${HIT_TARGET}`}
        >
          <SymbolView
            name="square.grid.2x2"
            size={sizing.iconSize > 24 ? sizing.iconSize : 20}
            tintColorClassName="accent-secondary-foreground"
          />
        </Pressable>
      ) : null}

      {props.keyboard ? (
        <Pressable
          accessibilityRole="switch"
          accessibilityLabel={gt`Keyboard`}
          accessibilityState={{
            checked: props.keyboard.checked,
            disabled: props.keyboard.disabled,
          }}
          disabled={props.keyboard.disabled}
          onPress={props.keyboard.onToggle}
          {...chipFocus("keyboard")}
          className={[
            "shrink-0 flex-row items-center justify-center gap-1.5 rounded-full px-4",
            HIT_TARGET,
            props.keyboard.checked ? "bg-primary" : "bg-secondary",
            props.keyboard.disabled ? "opacity-60" : "active:opacity-70",
          ].join(" ")}
        >
          <SymbolView
            name={
              props.keyboard.checked
                ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
                : { ios: "keyboard", android: "keyboard" }
            }
            size={18}
            tintColorClassName={
              props.keyboard.checked ? "accent-primary-foreground" : "accent-secondary-foreground"
            }
          />
          <AppText
            className={[
              "shrink text-sm font-t3-medium",
              props.keyboard.checked ? "text-primary-foreground" : "text-secondary-foreground",
            ].join(" ")}
          >
            {gt`Keyboard`}
          </AppText>
        </Pressable>
      ) : null}

      {props.inputMode ? (
        <Pressable
          accessibilityRole="switch"
          accessibilityLabel={gt`Input mode`}
          accessibilityHint={gt`Off maps touches directly. On moves a pointer with finger travel.`}
          accessibilityValue={{
            text: props.inputMode.pending
              ? gt`Switching input mode…`
              : props.inputMode.mode === "touchpad"
                ? gt`Touchpad`
                : gt`Direct Touch`,
          }}
          accessibilityState={{
            checked: props.inputMode.mode === "touchpad",
            disabled: props.inputMode.disabled,
            busy: props.inputMode.pending,
          }}
          disabled={props.inputMode.disabled}
          onPress={() => props.inputMode?.onSelect(nextInputMode(props.inputMode.mode))}
          {...chipFocus("inputMode")}
          className={[
            "shrink-0 flex-row items-center justify-center gap-1.5 rounded-full px-3",
            HIT_TARGET,
            props.inputMode.mode === "touchpad" ? "bg-primary" : "bg-secondary",
            props.inputMode.disabled ? "opacity-60" : "active:opacity-70",
          ].join(" ")}
        >
          <SymbolView
            name={
              props.inputMode.mode === "touchpad"
                ? { ios: "computermouse", android: "mouse" }
                : { ios: "hand.point.up.left", android: "touch_app" }
            }
            size={18}
            tintColorClassName={
              props.inputMode.mode === "touchpad"
                ? "accent-primary-foreground"
                : "accent-secondary-foreground"
            }
          />
          <AppText
            className={[
              "shrink text-sm font-t3-medium",
              props.inputMode.mode === "touchpad"
                ? "text-primary-foreground"
                : "text-secondary-foreground",
            ].join(" ")}
          >
            {props.inputMode.mode === "touchpad" ? gt`Touchpad` : gt`Direct Touch`}
          </AppText>
        </Pressable>
      ) : null}

      {props.zoomSlot ??
        (props.fitAvailable ? (
          <Pressable
            accessibilityRole="button"
            accessibilityLabel={props.fitLabel}
            accessibilityHint={props.fitHint}
            onPress={props.onFit}
            disabled={shareDisabled}
            {...chipFocus("fit")}
            className={`shrink-0 items-center justify-center rounded-full bg-secondary px-4 ${HIT_TARGET}`}
          >
            <AppText className="text-sm font-t3-medium text-secondary-foreground">Fit</AppText>
          </Pressable>
        ) : null)}

      <View
        accessibilityElementsHidden
        importantForAccessibility="no-hide-descendants"
        className="h-6 w-px shrink-0 bg-border"
      />
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={
          props.macName
            ? gt`Disconnect from ${{ name: props.macName.name }}`
            : gt`Disconnect from this Mac`
        }
        accessibilityHint="Stops sharing and goes back"
        onPress={() => {
          // Capture ownership when the confirmation opens; the confirm
          // re-checks it, so a replacement in between fails closed.
          const token = props.captureToken();
          // Each opening owns its hold: a late callback from an older alert
          // cannot release the confirmation that replaced it.
          const owner = newCapsuleHoldOwner();
          props.chrome?.hold("confirm", true, owner);
          Dialog.confirm({
            ...disconnectConfirmation(props.macName, token.owner),
            destructive: true,
            onCancel: () => props.chrome?.hold("confirm", false, owner),
            onConfirm: () => {
              // Keep this attempt's hold through the ownership check and the
              // hand-off to teardown; release only when it settles. The
              // disconnecting hold covers the in-flight part.
              void props
                .disconnect(token)
                .then((message) => {
                  if (message !== null) {
                    props.onDisconnectError(message);
                    return;
                  }
                  props.onDisconnected();
                })
                .finally(() => props.chrome?.hold("confirm", false, owner));
            },
          });
        }}
        disabled={props.disconnecting}
        {...chipFocus("disconnect")}
        style={{ marginLeft: 8 }}
        className={`shrink-0 items-center justify-center rounded-full bg-danger px-4 ${HIT_TARGET}`}
      >
        <AppText className="text-sm font-t3-bold text-danger-foreground">Disconnect</AppText>
      </Pressable>
    </View>
  );
}

/**
 * The handle is the only way back to Disconnect while the controls are
 * hidden. It names the action because a display grant can precede the
 * first picture from that display.
 *
 * The grip and label sit on the opaque `secondary` token pair the capsule's
 * own chips use, so their contrast comes from the theme and not from the
 * picture or the glass material behind them.
 */
export function MirrorControlHandle(props: { readonly onShow: () => void }) {
  const gt = useGT();
  const label = gt`Show controls`;
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={label}
      onPress={props.onShow}
      className={`items-center justify-center ${HIT_TARGET}`}
    >
      <GlassSurface
        glassEffectStyle="regular"
        style={{ borderRadius: MOBILE_SHAPE.glass }}
        className="max-w-56 flex-row items-center p-1"
      >
        <View className="shrink flex-row items-center gap-2 rounded-full bg-secondary px-3 py-1.5">
          <View className="h-1 w-5 shrink-0 rounded-full bg-secondary-foreground/80" />
          <AppText
            numberOfLines={1}
            ellipsizeMode="middle"
            className="shrink text-sm font-t3-medium text-secondary-foreground"
          >
            {label}
          </AppText>
        </View>
      </GlassSurface>
    </Pressable>
  );
}

/** Duration the floating capsule waits before collapsing to a handle. */
export const MIRROR_CAPSULE_IDLE_MS = 4000;

/** Width animation for show/hide, from the shared motion tokens. */
export const MIRROR_CAPSULE_ANIMATION_MS = MOBILE_MOTION.adjust;
