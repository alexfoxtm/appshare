import { SymbolView, type AndroidSymbol } from "expo-symbols";

import { SymbolView as AppSymbolView } from "../../components/ui/AppSymbol";

/**
 * The quick action's decorative glyph on Android: expo-symbols draws the real
 * Material Symbols font, so the quick actions keep true Material glyphs
 * without remapping unrelated icons in AppSymbol. The bundled font draws
 * `star` and `star_border` as one filled glyph (both codepoints shape to
 * glyph 3301), so the favorite toggle takes AppSymbol's distinct star vectors.
 */
export function QuickActionGlyph(props: {
  readonly name: { readonly android: AndroidSymbol };
  readonly size: number;
  readonly tintColor: string;
}) {
  const { android } = props.name;
  if (android === "star" || android === "star_border") {
    return (
      <AppSymbolView
        name={android === "star" ? "star.fill" : "star"}
        size={props.size}
        tintColor={props.tintColor}
      />
    );
  }
  return <SymbolView name={{ android }} size={props.size} tintColor={props.tintColor} />;
}
