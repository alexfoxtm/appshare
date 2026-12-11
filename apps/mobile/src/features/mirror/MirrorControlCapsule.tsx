/**
 * The floating (or deck-docked) control capsule: Display, Fit, Disconnect.
 *
 * Ferry-inspired placement (one centred pill over the full picture, with
 * Disconnect on the bar), AppShare look (glass/tonal capsule, text chips).
 * No shapes, icons or colours are borrowed from either reference app.
 *
 * Round 1 scope: the input segment (Touch/Trackpad) and the Keyboard button
 * are slots only — the module exposes no input-mode or key-send API, so
 * they stay hidden rather than faked. Spaces likewise stays out of the
 * popover. Each omission is a parity-lane backlog item, not a placeholder.
 */

import { Pressable, View } from "react-native";

import { MOBILE_MOTION, MOBILE_SHAPE } from "../../lib/designTokens";
import { AppText } from "../ui/AppText";
import { SymbolView } from "../ui/AppSymbol";
import * as Dialog from "../ui/Dialog";
import { GlassSurface } from "../ui/GlassSurface";
import { useAndroidControlSizing } from "../ui/useAndroidControlSizing";

export const MIRROR_CAPSULE_HEIGHT = 56;

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

export function MirrorControlCapsule(props: {
  readonly displayName: string;
  readonly macName: string;
  readonly fitAvailable: boolean;
  readonly labels: boolean;
  readonly docked: boolean;
  readonly maxWidth: number;
  readonly onOpenDisplay: () => void;
  readonly onFit: () => void;
  readonly onDisconnected: () => void;
  readonly onDisconnectError: (message: string) => void;
  readonly disconnect: () => Promise<string | null>;
}) {
  const sizing = useAndroidControlSizing();
  return (
    <GlassSurface
      glassEffectStyle="regular"
      accessibilityRole="toolbar"
      accessibilityLabel="Mirror controls"
      style={{
        borderRadius: MOBILE_SHAPE.glass,
        maxWidth: props.maxWidth,
        height: MIRROR_CAPSULE_HEIGHT,
        alignSelf: "center",
      }}
      className="flex-row items-center gap-2 px-3"
    >
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={`Display, ${props.displayName}. Open display options`}
        accessibilityHint="Shows screens and windows to share"
        onPress={props.onOpenDisplay}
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

      {props.fitAvailable ? (
        <Pressable
          accessibilityRole="button"
          accessibilityLabel="Fit picture to screen"
          accessibilityHint="Zooms out to show the whole Mac screen"
          onPress={props.onFit}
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
        accessibilityHint="Stops sharing and returns to Environments"
        onPress={() => {
          Dialog.confirm({
            title: `Disconnect from ${props.macName}?`,
            confirmText: "Disconnect",
            destructive: true,
            onConfirm: () => {
              void props.disconnect().then((message) => {
                if (message !== null) {
                  props.onDisconnectError(message);
                  return;
                }
                props.onDisconnected();
              });
            },
          });
        }}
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
