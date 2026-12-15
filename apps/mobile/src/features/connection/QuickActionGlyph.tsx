import type { SFSymbol } from "expo-symbols";

import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";

/**
 * The quick action's decorative glyph on Apple and web: the real SF Symbol
 * through AppSymbol. Metro resolves QuickActionGlyph.android.tsx on Android,
 * where the glyph is a Material Symbol instead.
 */
export function QuickActionGlyph(props: {
  readonly name: { readonly ios: SFSymbol };
  readonly size: number;
  readonly tintColor: string;
}) {
  // Apple only reads name.ios; the Android file resolves the material name,
  // drawing the favorite toggle with AppSymbol's distinct star vectors.
  return (
    <SymbolView
      name={props.name as unknown as AppSymbolName}
      size={props.size}
      tintColor={props.tintColor}
    />
  );
}
