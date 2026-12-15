import type { ComponentProps } from "react";
import type { SymbolView } from "./AppSymbol";

type SymbolName = ComponentProps<typeof SymbolView>["name"];

export interface SliderRowProps {
  readonly accessibilityLabel?: string;
  readonly disabled?: boolean;
  readonly icon: SymbolName;
  readonly minimumIcon?: SymbolName;
  readonly maximumIcon?: SymbolName;
  readonly label: string;
  /** Formats a slider value for display and for the accessibility announcement. */
  readonly formatValue: (value: number) => string;
  readonly min: number;
  readonly max: number;
  readonly step: number;
  readonly value: number;
  readonly onChange: (value: number) => void;
}
