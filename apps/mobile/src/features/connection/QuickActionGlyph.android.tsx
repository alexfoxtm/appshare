import { SymbolView, type AndroidSymbol } from "expo-symbols";

/**
 * The quick action's decorative glyph on Android: expo-symbols draws the real
 * Material Symbols font, so the quick actions keep true Material glyphs
 * without remapping unrelated icons in AppSymbol.
 */
export function QuickActionGlyph(props: {
  readonly name: { readonly android: AndroidSymbol };
  readonly size: number;
  readonly tintColor: string;
}) {
  return (
    <SymbolView
      name={{ android: props.name.android }}
      size={props.size}
      tintColor={props.tintColor}
    />
  );
}
