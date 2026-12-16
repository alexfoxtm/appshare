/**
 * The zoom chip: while the picture is magnified past fit, it names the factor
 * and returns to the whole picture in one tap. The stage places it (see
 * `deriveZoomChipRect`); this file only draws it and resolves the words.
 */

import { useGT } from "gt-react-native";
import { useMemo } from "react";
import { Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { useFormattingLocale } from "../../i18n/formattingLocale";
import type { MirrorRect } from "./mirrorLayout.ts";

export function MirrorZoomChip(props: {
  readonly rect: MirrorRect;
  /** The settled magnification; never a pinch frame. */
  readonly scale: number;
  readonly onFit: () => void;
}) {
  const gt = useGT();
  const locale = useFormattingLocale();
  // One decimal, in the locale's own digits and separator: 1.5× reads 1,5×
  // where the comma is the decimal mark, and a near-fit 1.02× never claims 1×.
  const factor = useMemo(
    () =>
      new Intl.NumberFormat(locale, { minimumFractionDigits: 1, maximumFractionDigits: 1 }).format(
        props.scale,
      ),
    [locale, props.scale],
  );
  return (
    <Pressable
      accessibilityRole="button"
      // Both what is shown and what a press does: the factor alone is no action.
      accessibilityLabel={gt`Zoom ${{ factor }}×, tap to fit`}
      onPress={props.onFit}
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        height: props.rect.height,
      }}
      className="min-h-[44px] flex-row items-center justify-center gap-1 rounded-full border border-white/15 bg-black/60 px-2 active:opacity-70 focus:border-2 focus:border-[#0A84FF]"
    >
      <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
        <SymbolView
          name="arrow.down.right.and.arrow.up.left"
          size={14}
          tintColorClassName="accent-[#F5F5F5]"
        />
      </View>
      <AppText
        numberOfLines={1}
        adjustsFontSizeToFit
        className="text-[13px] font-t3-bold text-[#F5F5F5]"
      >
        {factor}×
      </AppText>
    </Pressable>
  );
}
