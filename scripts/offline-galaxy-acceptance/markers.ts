// The diagnostic vocabulary of the Android mirror module. The drift test in
// checker.node-test.ts compares these lists with the enums in MirrorSession.kt
// and MirrorHevcDecoder.kt, so a new reason cannot silently escape the checker.
export const HEVC_TAG = "AppShareHevc";
export const MIRROR_TAG = "AppShareMirror";

export const SYNC_LOSS_PREFIX = "sync loss";
export const CONTROL_WITHDRAWAL_PREFIX = "control withdrawal";

export const DECODER_LOSS_LABELS: readonly string[] = [
  "MALFORMED",
  "ANNEX_B_OVERSIZE",
  "UNTRACKED_PARAMETERS",
  "FEEDER_BACKLOG",
  "FEEDER_REJECTION",
  "CODEC_ERROR",
];

export const CONTROL_STOP_LABELS: readonly string[] = [
  "DECODER_LOSS",
  "PARAMETER_SWITCH",
  "OWED_RELEASE",
  "SURFACE_LOSS",
  "WINDOW_FOCUS_LOSS",
  "VIEW_HIDDEN",
  "PANE_COLLAPSED",
  "REGRANT",
  "CATALOG_PAUSE",
  "USER_ACTION",
  "QUEUE_SATURATION",
  "INVALID_INPUT",
  "AUTHORITY_LOSS",
];

export const FEEDER_BACKLOG = "FEEDER_BACKLOG";
export const DECODER_LOSS = "DECODER_LOSS";
export const USER_ACTION = "USER_ACTION";

const DECODER_LOSS_SET: ReadonlySet<string> = new Set(DECODER_LOSS_LABELS);
const CONTROL_STOP_SET: ReadonlySet<string> = new Set(CONTROL_STOP_LABELS);

export function isDecoderLossLabel(label: string): boolean {
  return DECODER_LOSS_SET.has(label);
}

export function isControlStopLabel(label: string): boolean {
  return CONTROL_STOP_SET.has(label);
}
