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
 * receiver exist; the sheet keeps Spaces everywhere. The input segment
 * (Touch/Trackpad) and the Keyboard button stay absent: the module exposes
 * no API for them, so they are not faked.
 */

import { Pressable, View } from "react-native";
import type { ElementRef, Ref } from "react";

import { MOBILE_MOTION, MOBILE_SHAPE } from "../../lib/designTokens";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import * as Dialog from "../../components/ui/Dialog";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import type { MirrorActionToken } from "./useMirrorSession";

export const MIRROR_CAPSULE_HEIGHT = 56;
/** Docked top padding inside the deck; the popover accounts the same pad. */
export const MIRROR_DOCKED_TOP_PAD = 12;

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

export function MirrorControlCapsule(props: {
  readonly displayName: string;
  readonly macName: string;
  readonly fitAvailable: boolean;
  readonly fitLabel: string;
  readonly fitHint: string;
  readonly labels: boolean;
  readonly maxWidth: number;
  readonly acting: boolean;
  /** Teardown runs in its own lane: a pending first frame never disables it. */
  readonly disconnecting: boolean;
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
  /** Ownership captured when the confirmation opens, checked at confirm. */
  readonly captureToken: () => MirrorActionToken;
  readonly onOpenDisplay: () => void;
  readonly onFit: () => void;
  readonly onDisconnected: () => void;
  readonly onDisconnectError: (message: string) => void;
  readonly disconnect: (token: MirrorActionToken) => Promise<string | null>;
}) {
  const sizing = useAndroidControlSizing();
  const shareDisabled = props.acting || props.disconnecting;
  return (
    <GlassSurface
      glassEffectStyle="regular"
      accessibilityRole="toolbar"
      accessibilityLabel="Mirror controls"
      style={{
        borderRadius: MOBILE_SHAPE.glass,
        maxWidth: props.maxWidth,
        height: MIRROR_CAPSULE_HEIGHT,
      }}
      className="flex-row items-center gap-2 px-3"
    >
      <Pressable
        ref={props.displayButtonRef}
        accessibilityRole="button"
        accessibilityLabel={`Display, ${props.displayName}. Open display options`}
        accessibilityHint="Shows screens and windows to share"
        onPress={props.onOpenDisplay}
        disabled={shareDisabled}
        className={`flex-row items-center justify-center gap-1.5 rounded-full bg-secondary px-3 ${HIT_TARGET}`}
      >
        <SymbolView
          name="desktopcomputer"
          size={sizing.iconSize > 24 ? sizing.iconSize : 20}
          tintColorClassName="accent-secondary-foreground"
        />
        {props.labels ? (
          <AppText
            numberOfLines={1}
            className="max-w-32 shrink text-sm font-t3-medium text-secondary-foreground"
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
          className={`items-center justify-center rounded-full bg-secondary px-3 ${HIT_TARGET}`}
        >
          <SymbolView
            name="square.grid.2x2"
            size={sizing.iconSize > 24 ? sizing.iconSize : 20}
            tintColorClassName="accent-secondary-foreground"
          />
        </Pressable>
      ) : null}

      {props.fitAvailable ? (
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={props.fitLabel}
          accessibilityHint={props.fitHint}
          onPress={props.onFit}
          disabled={shareDisabled}
          className={`items-center justify-center rounded-full bg-secondary px-4 ${HIT_TARGET}`}
        >
          <AppText className="text-sm font-t3-medium text-secondary-foreground">Fit</AppText>
        </Pressable>
      ) : null}

      <View
        accessibilityElementsHidden
        importantForAccessibility="no-hide-descendants"
        className="h-6 w-px bg-border"
      />
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={`Disconnect from ${props.macName}`}
        accessibilityHint="Stops sharing and goes back"
        onPress={() => {
          // Capture ownership when the confirmation opens; the confirm
          // re-checks it, so a replacement in between fails closed.
          const token = props.captureToken();
          Dialog.confirm({
            title: `Disconnect from ${props.macName}?`,
            confirmText: "Disconnect",
            destructive: true,
            onConfirm: () => {
              void props.disconnect(token).then((message) => {
                if (message !== null) {
                  props.onDisconnectError(message);
                  return;
                }
                props.onDisconnected();
              });
            },
          });
        }}
        disabled={props.disconnecting}
        style={{ marginLeft: 8 }}
        className={`items-center justify-center rounded-full bg-danger px-4 ${HIT_TARGET}`}
      >
        <AppText className="text-sm font-t3-bold text-danger-foreground">Disconnect</AppText>
      </Pressable>
    </GlassSurface>
  );
}

/** Duration the floating capsule waits before collapsing to a handle. */
export const MIRROR_CAPSULE_IDLE_MS = 4000;

/** Width animation for show/hide, from the shared motion tokens. */
export const MIRROR_CAPSULE_ANIMATION_MS = MOBILE_MOTION.adjust;
