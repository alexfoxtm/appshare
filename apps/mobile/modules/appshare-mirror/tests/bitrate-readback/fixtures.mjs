/**
 * Native-shaped kind 16 payloads (HostSettingsState as JSONEncoder writes them)
 * and the 60/120 fps x Retina/Standard vectors the readback harness runs on.
 * Synthetic: a 756 x 490-point window on a 2x display.
 */

/** StreamProtocol's `QualityPreset` raw values, ascending (per 60 fps). */
export const PRESETS = {
  low: 4_000_000,
  efficient: 8_000_000,
  balanced: 15_000_000,
  high: 25_000_000,
  pro: 40_000_000,
  ultra: 80_000_000,
  extreme: 150_000_000,
};

/** `SettingsChoices` as this build copies them: what a host without `choices` offers. */
export const MAX_FPS_CHOICES = [60, 120];
export const CAPTURE_SCALE_CHOICES = [2, 1];

/** The shared window in Mac points, and the display's own scale. */
export const WINDOW_POINTS = { width: 756, height: 490 };
export const DISPLAY_SCALE = 2;

/** The four readback vectors: both rates the Mac offers, at both capture scales. */
export const VECTORS = [
  { id: "60fps-retina", fps: 60, captureScale: 2 },
  { id: "60fps-standard", fps: 60, captureScale: 1 },
  { id: "120fps-retina", fps: 120, captureScale: 2 },
  { id: "120fps-standard", fps: 120, captureScale: 1 },
];

/** HEVC wants even sides; every capture rounds down to one (`evenPixels`). */
export function evenPixels(value) {
  return Math.floor(value) & ~1;
}

/**
 * The running line for one target: pixels at the allowed capture scale, the
 * panel-and-ceiling rate, and the published `mbps` - the per-60 preset, not
 * the encoder's fps-scaled target (StreamCoordinator:4520; 4191 feeds the
 * encoder `bitrate * fps / 60`).
 */
export function streamAt(vector, { bitrate, maxFPS, captureScale }) {
  const fps = Math.min(maxFPS, vector.fps);
  const scale = Math.min(captureScale, DISPLAY_SCALE);
  return {
    width: evenPixels(WINDOW_POINTS.width * scale),
    height: evenPixels(WINDOW_POINTS.height * scale),
    fps,
    mbps: Math.floor(bitrate / 1_000_000),
    onVirtualDisplay: false,
  };
}

/** The encoder's target in whole Mbps: the per-60 preset scaled by the running rate. */
export function encoderTargetMbps(bitrate, fps) {
  return Math.floor((bitrate * fps) / 60 / 1_000_000);
}

/**
 * One kind 16 payload, serialized as the Mac sends it. `stream` is the
 * pipeline as it last started (null while nothing streams); `answering` is set
 * only in the reply to one device's change; `choices` is the optional later
 * field a Mac may send for its own menu choices.
 */
export function kind16({
  bitrate = PRESETS.low,
  maxFPS = 60,
  captureScale = 2,
  stream = null,
  answering,
  away,
  choices,
  sessionPaired = true,
  persistent = true,
  virtualDisplayAvailable = true,
  softwareEncoder = false,
  directWireless = false,
  sendAudio = false,
  prioritizeSpeed = false,
  virtualDisplay = false,
} = {}) {
  const payload = {
    settings: {
      maxFPS,
      bitrate,
      captureScale,
      prioritizeSpeed,
      virtualDisplay,
      directWireless,
      sendAudio,
    },
    persistent,
    virtualDisplayAvailable,
    softwareEncoder,
    sessionPaired,
  };
  if (stream !== null && stream !== undefined) payload.stream = stream;
  if (answering !== undefined && answering !== null) payload.answering = answering;
  if (away !== undefined && away !== null) payload.away = away;
  if (choices !== undefined && choices !== null) payload.choices = choices;
  return payload;
}

/** The JSON text of a kind 16 payload, as it crosses the wire. */
export function kind16Text(options) {
  return JSON.stringify(kind16(options));
}

/** Away from home: both qualities, which one runs, which one this link sets. */
export function awayQuality({
  homeBitrate = PRESETS.balanced,
  awayBitrate = PRESETS.low,
  thisConnectionAway = false,
  awayRunning = false,
  homeCaptureScale = 2,
  awayCaptureScale = 1,
} = {}) {
  return {
    homeBitrate,
    homeCaptureScale,
    awayBitrate,
    awayCaptureScale,
    thisConnectionAway,
    awayRunning,
  };
}

/** The Mac's own menu choices, as a host that sends `choices` lists them. */
export function settingsChoices({
  maxFPS = MAX_FPS_CHOICES,
  captureScale = CAPTURE_SCALE_CHOICES,
  bitrate = Object.values(PRESETS),
} = {}) {
  return { maxFPS, captureScale, bitrate };
}
