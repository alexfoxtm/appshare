import { T, useGT } from "gt-react-native";
import type { ElementRef, Ref } from "react";
import { Pressable, StyleSheet, View } from "react-native";
import Svg, { Defs, RadialGradient, Rect, Stop } from "react-native-svg";

import { AppText as Text } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { cn } from "../../lib/cn";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";

const SCAN_CARD_HEIGHT = 250;
const SCAN_RETICLE_SIZE = 150;
const SCAN_RETICLE_TOP = 36;
const SCAN_RETICLE_RADIUS = 28;

/**
 * The idle scan surface, extracted from T3 Code (MIT),
 * `apps/mobile/src/features/connection/ConnectionsNewRouteScreen.tsx` at
 * 7baf3b25d018ec8a719c81a55898346d978486e3:302-305, 315-334, 354-386.
 * The camera, its callbacks, the route caption and the surrounding form stay
 * out: AppShare opens its own native scanner, so this card is only the press
 * target. `disabled` replaces the upstream `cameraActive` state.
 */
export function PairingScanCard(props: {
  readonly disabled: boolean;
  readonly onScanPress: () => void;
  /** The press target, so a cancelled scanner can return focus to it. */
  readonly ref?: Ref<ElementRef<typeof Pressable>>;
}) {
  const gt = useGT();
  const light = useAppearancePreferences().themeAppearance === "light";
  return (
    <Pressable
      ref={props.ref}
      accessibilityRole={props.disabled ? undefined : "button"}
      accessibilityLabel={props.disabled ? undefined : gt`Scan to connect`}
      accessibilityHint={
        props.disabled
          ? undefined
          : gt`Opens the scanner and connects to the Mac that shows the code.`
      }
      disabled={props.disabled}
      onPress={props.onScanPress}
      className={cn(
        "overflow-hidden rounded-[26px] border-continuous",
        light ? "bg-white" : "bg-black",
      )}
      style={{ minHeight: SCAN_CARD_HEIGHT }}
    >
      <Svg accessibilityElementsHidden height="100%" style={StyleSheet.absoluteFill} width="100%">
        <Defs>
          <RadialGradient id="pairing-scan-backdrop" cx="50%" cy="50%" r="50%">
            <Stop offset="0%" stopColor={light ? "#f4f4f5" : "#2e2e2e"} />
            <Stop offset="100%" stopColor={light ? "#d9d9dc" : "#0e0e0e"} />
          </RadialGradient>
        </Defs>
        <Rect fill="url(#pairing-scan-backdrop)" height="100%" width="100%" />
      </Svg>

      <View
        pointerEvents="none"
        className="items-center pb-9"
        style={{ paddingTop: SCAN_RETICLE_TOP }}
      >
        <View
          className={cn(
            "items-center justify-center gap-2 border-continuous border-[3px]",
            light ? "border-black/70" : "border-white/80",
          )}
          style={{
            borderRadius: SCAN_RETICLE_RADIUS,
            minHeight: SCAN_RETICLE_SIZE,
            width: SCAN_RETICLE_SIZE,
            maxWidth: "100%",
            padding: 12,
          }}
        >
          <SymbolView
            name="qrcode.viewfinder"
            size={44}
            tintColorClassName={light ? "accent-black/60" : "accent-white/70"}
            type="monochrome"
            weight="light"
          />
          <Text
            className={cn(
              "text-center font-t3-medium text-sm",
              light ? "text-black/70" : "text-white/80",
            )}
          >
            <T>Scan to connect</T>
          </Text>
          <Text className={cn("text-center text-xs", light ? "text-black/60" : "text-white/60")}>
            <T>Connects to the Mac showing the code.</T>
          </Text>
        </View>
      </View>
    </Pressable>
  );
}
