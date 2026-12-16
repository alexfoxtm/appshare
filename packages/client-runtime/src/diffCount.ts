// The app is English only: count separators never follow the phone.
const DIFF_COUNT_FORMAT = new Intl.NumberFormat("en-US");

export function formatDiffCount(count: number): string {
  return DIFF_COUNT_FORMAT.format(count);
}
