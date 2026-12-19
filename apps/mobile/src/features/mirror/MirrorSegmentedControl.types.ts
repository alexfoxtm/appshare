export interface MirrorSegmentedControlProps {
  /** The segment labels, in display order. */
  readonly labels: readonly string[];
  /** The picked segment, or -1 when nothing is picked. */
  readonly selectedIndex: number;
  /** Segments that stay visible but cannot be picked. */
  readonly disabledIndices?: readonly number[];
  /** The whole control ignores taps. */
  readonly disabled?: boolean;
  /** Names the control for assistive technology. */
  readonly accessibilityLabel?: string;
  readonly onChange: (index: number) => void;
}
