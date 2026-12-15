/**
 * A JS model of both ends of the Mirror quality readback, from the native
 * sources (MirrorSession.kt device rules; HostSettings.swift and
 * StreamCoordinator.swift host answers) and run without a device. It proves
 * the readback model; visible sharpness needs the Galaxy.
 */

import {
  CAPTURE_SCALE_CHOICES,
  MAX_FPS_CHOICES,
  PRESETS,
  kind16,
  settingsChoices,
  streamAt,
} from "./fixtures.mjs";

/** StreamProtocol's `QualityPreset` raw values, ascending (per 60 fps). */
const QUALITY_PRESETS = Object.values(PRESETS);
const MAX_BITRATE = 200_000_000;
const INT_MAX = 2_147_483_647;

export const QUALITY_FIELDS = ["maxFPS", "bitrate", "captureScale"];

/** The kind 17 key for each field (MirrorQualityField). */
export const FIELD_KEY = { maxFPS: "maxFPS", bitrate: "bitrate", captureScale: "captureScale" };

/** An error the native module reports as `{ code, message }`. */
export class MirrorModelError extends Error {
  constructor(code, message) {
    super(message);
    this.name = "MirrorModelError";
    this.code = code;
  }
}

const isObject = (value) => typeof value === "object" && value !== null && !Array.isArray(value);

// MARK: - Kind 16 parsing (MirrorHostSettings.kt)

function settingsInt(object, key, minimum, maximum) {
  const value = object[key];
  if (typeof value !== "number" || !Number.isFinite(value))
    throw new TypeError(`not a number: ${key}`);
  if (!Number.isInteger(value)) throw new TypeError(`not a whole number: ${key}`);
  if (value < minimum || value > maximum) throw new RangeError(`out of range: ${key}`);
  return value;
}

function settingsIntOrNull(object, key) {
  if (!(key in object) || object[key] === null) return null;
  return settingsInt(object, key, 0, INT_MAX);
}

function settingsBoolean(object, key) {
  const value = object[key];
  if (typeof value !== "boolean") throw new TypeError(`not a boolean: ${key}`);
  return value;
}

function settingsNumber(object, key) {
  const value = object[key];
  if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) {
    throw new TypeError(`not a positive number: ${key}`);
  }
  return value;
}

function settingsObject(object, key) {
  const value = object[key];
  if (!isObject(value)) throw new TypeError(`not an object: ${key}`);
  return value;
}

function settingsObjectOrNull(object, key) {
  if (!(key in object) || object[key] === null) return null;
  return settingsObject(object, key);
}

function intArrayOrNull(object, key, minimum, maximum) {
  if (!(key in object) || object[key] === null) return null;
  const array = object[key];
  if (!Array.isArray(array)) throw new TypeError(`not an array: ${key}`);
  return [
    ...new Set(
      array.map((value) => {
        if (typeof value !== "number" || !Number.isFinite(value) || !Number.isInteger(value)) {
          throw new TypeError(`not a whole number: ${key}`);
        }
        if (value < minimum || value > maximum) throw new RangeError(`out of range: ${key}`);
        return value;
      }),
    ),
  ];
}

function scaleArrayOrNull(object, key) {
  if (!(key in object) || object[key] === null) return null;
  const array = object[key];
  if (!Array.isArray(array)) throw new TypeError(`not an array: ${key}`);
  return [
    ...new Set(
      array.map((value) => {
        if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) {
          throw new TypeError(`not a positive number: ${key}`);
        }
        return value;
      }),
    ),
  ];
}

function parseChoices(json) {
  try {
    return {
      maxFPS: intArrayOrNull(json, "maxFPS", 1, 1_000),
      captureScale: scaleArrayOrNull(json, "captureScale"),
      bitrate: intArrayOrNull(json, "bitrate", 1, MAX_BITRATE),
    };
  } catch {
    // Advisory: a malformed list never costs the settings.
    return null;
  }
}

/**
 * Parses one kind 16 payload (JSON text or bytes) as the Galaxy module does.
 * Null when it is not the Mac's JSON: a missing or mistyped field the module
 * reads rejects the whole message, and unknown fields are ignored.
 */
export function parseKind16(payload) {
  try {
    const text =
      typeof payload === "string"
        ? payload
        : new TextDecoder("utf-8", { fatal: true }).decode(payload);
    const root = JSON.parse(text);
    if (!isObject(root)) return null;
    const settings = settingsObject(root, "settings");
    const stream = settingsObjectOrNull(root, "stream");
    const away = settingsObjectOrNull(root, "away");
    const choices = settingsObjectOrNull(root, "choices");
    return {
      bitrate: settingsInt(settings, "bitrate", 1, MAX_BITRATE),
      maxFPS: settingsInt(settings, "maxFPS", 1, 1_000),
      captureScale: settingsNumber(settings, "captureScale"),
      stream:
        stream === null
          ? null
          : {
              width: settingsInt(stream, "width", 0, 16_384),
              height: settingsInt(stream, "height", 0, 16_384),
              fps: settingsInt(stream, "fps", 1, 1_000),
              mbps: settingsInt(stream, "mbps", 0, 100_000),
            },
      away:
        away === null
          ? null
          : {
              homeBitrate: settingsInt(away, "homeBitrate", 1, MAX_BITRATE),
              awayBitrate: settingsInt(away, "awayBitrate", 1, MAX_BITRATE),
              thisConnectionAway: settingsBoolean(away, "thisConnectionAway"),
              awayRunning: settingsBoolean(away, "awayRunning"),
            },
      answering: settingsIntOrNull(root, "answering"),
      choices: choices === null ? null : parseChoices(choices),
    };
  } catch {
    return null;
  }
}

// MARK: - Field rules (MirrorQualityField)

/** This field's value in one kind 16 state. */
export function readField(field, settings) {
  switch (field) {
    case "maxFPS":
      return settings.maxFPS;
    case "bitrate":
      return settings.bitrate;
    case "captureScale":
      return settings.captureScale;
  }
  throw new Error(`unknown field: ${field}`);
}

/** What the Mac offers for this field: its own list when it sent one, else the build's. */
export function choicesOf(field, settings) {
  switch (field) {
    case "maxFPS":
      return settings.choices?.maxFPS?.length ? settings.choices.maxFPS : MAX_FPS_CHOICES;
    case "bitrate":
      return settings.choices?.bitrate?.length ? settings.choices.bitrate : QUALITY_PRESETS;
    case "captureScale":
      return settings.choices?.captureScale?.length
        ? settings.choices.captureScale
        : CAPTURE_SCALE_CHOICES;
  }
  throw new Error(`unknown field: ${field}`);
}

/** The exact value this field can send, or null when `value` is not one. */
export function exactField(field, value) {
  if (field === "captureScale") {
    return Number.isFinite(value) && value > 0 ? value : null;
  }
  return Number.isFinite(value) && Number.isInteger(value) && value >= 1 && value <= INT_MAX
    ? value
    : null;
}

// MARK: - Device session model (MirrorSession.kt)

/**
 * The quality half of MirrorSession: hostSettings, pins, one waiter and the
 * token. No connection, share or picture state: a quality change touches none
 * of them, and the harness asserts that by looking at the writes.
 */
export class MirrorQualityModel {
  constructor() {
    /** The Mac's settings as kind 16 last reported them; null before the first. */
    this.hostSettings = null;
    /** field -> { value, restore, away }: this device's acknowledged change per field. */
    this.pins = new Map();
    /** The one change waiting for its answer. */
    this.waiter = null;
    /** Strictly increasing for the process, never reset (the Mac's token rule). */
    this.token = 0;
    /** Every kind 17 this device sent, in order: { token, field, value, payload }. */
    this.writes = [];
  }

  /** This device's pinned value of one field, or null while Auto. */
  pinned(field) {
    return this.pins.get(field)?.value ?? null;
  }

  /** The value of one field waiting for its readback, or null when none waits. */
  pending(field) {
    return this.waiter?.field === field ? this.waiter.target : null;
  }

  /** The payload the native module hands JS for each settled answer. */
  snapshot() {
    const state = this.hostSettings;
    return {
      supported: true,
      bitrate: state.bitrate,
      maxFPS: state.maxFPS,
      captureScale: state.captureScale,
      stream: state.stream,
      away: state.away,
      pinnedBitrate: this.pinned("bitrate"),
      pinnedMaxFPS: this.pinned("maxFPS"),
      pinnedCaptureScale: this.pinned("captureScale"),
      pendingBitrate: this.pending("bitrate"),
      pendingMaxFPS: this.pending("maxFPS"),
      pendingCaptureScale: this.pending("captureScale"),
      presets: choicesOf("bitrate", state),
      maxFPSChoices: choicesOf("maxFPS", state),
      captureScaleChoices: choicesOf("captureScale", state),
    };
  }

  /**
   * One kind 16 from the Mac (receiveHostSettings). Returns whether it was
   * accepted and whether it settled a waiting change. A malformed payload is
   * ignored whole, as the native parser does.
   */
  receive(payload) {
    const settings = parseKind16(payload);
    if (settings === null) return { accepted: false, answered: false };
    this.hostSettings = settings;
    const away = settings.away?.thisConnectionAway === true;
    const waiter = this.waiter;
    let answered = false;
    if (waiter !== null && settings.answering === waiter.token) {
      this.waiter = null;
      const current = readField(waiter.field, settings);
      const applied = current === waiter.target;
      if (applied && waiter.automatic) {
        this.pins.delete(waiter.field);
      } else if (applied) {
        this.pins.set(waiter.field, {
          value: waiter.target,
          restore: waiter.away === away ? waiter.restore : null,
          away,
        });
      } else {
        // A refusal keeps the Mac's own value: a pin survives only while it
        // still names what the Mac runs, in the same domain.
        const pin = this.pins.get(waiter.field);
        if (pin !== undefined && (pin.value !== current || pin.away !== away))
          this.pins.delete(waiter.field);
      }
      answered = true;
      const answer = {
        field: waiter.field,
        requested: waiter.target,
        automatic: waiter.automatic,
        applied,
        settings: this.snapshot(),
      };
      waiter.resolve(answer);
    } else {
      // A plain host update, or an answer to a change no longer waiting:
      // either can move a value or the domain under a pin.
      for (const field of QUALITY_FIELDS) {
        const pin = this.pins.get(field);
        if (pin !== undefined && (pin.value !== readField(field, settings) || pin.away !== away)) {
          this.pins.delete(field);
        }
      }
      if (
        waiter !== null &&
        (waiter.restore !== readField(waiter.field, settings) || waiter.away !== away)
      ) {
        waiter.restore = null;
      }
    }
    return { accepted: true, answered };
  }

  /**
   * Sets one field to one of the Mac's choices, or returns it to Auto with
   * null (changeQualityField). Resolves with the answer's readback, after the
   * Mac's kind 16 carrying this change's token; a value that changes nothing
   * settles at once and writes nothing.
   */
  async change(field, value) {
    const state = this.hostSettings;
    if (state === null) throw new MirrorModelError("notConnected", "The Mac is not connected.");
    if (this.waiter !== null) throw new MirrorModelError("busy", "A change is already waiting.");
    const away = state.away?.thisConnectionAway === true;
    const choices = choicesOf(field, state);
    const exact = value === null || value === undefined ? null : exactField(field, value);
    if (value !== null && value !== undefined && exact === null) {
      throw new MirrorModelError("notOffered", "This Mac is not offering that.");
    }
    // Never send a value the Mac does not offer: its choices are the gate.
    if (exact !== null && !choices.includes(exact)) {
      throw new MirrorModelError("notOffered", "This Mac is not offering that.");
    }
    const pin = this.pins.get(field);
    const current = readField(field, state);
    let target;
    if (exact === null) {
      if (pin === undefined) {
        target = null;
      } else if (current !== pin.value || away !== pin.away) {
        // The Mac's value or domain moved on: Auto leaves its choice alone.
        this.pins.delete(field);
        target = null;
      } else if (
        pin.restore === null ||
        pin.restore === pin.value ||
        !choices.includes(pin.restore)
      ) {
        this.pins.delete(field);
        target = null;
      } else {
        target = pin.restore;
      }
    } else if (current === exact) {
      // A no-op is not ownership: selecting the running value records nothing.
      if (pin !== undefined && (pin.value !== exact || pin.away !== away)) this.pins.delete(field);
      target = null;
    } else {
      target = exact;
    }
    if (target === null) {
      return {
        field,
        requested: exact,
        automatic: exact === null,
        applied: true,
        settings: this.snapshot(),
      };
    }
    const token = ++this.token;
    const write = { token, field, value: target, payload: { token, [FIELD_KEY[field]]: target } };
    this.writes.push(write);
    return new Promise((resolve) => {
      this.waiter = {
        token,
        field,
        target,
        automatic: exact === null,
        restore: exact === null ? null : current,
        away,
        resolve,
      };
    });
  }
}

// MARK: - Mac host model (HostSettings.swift, DeviceSettings.swift, StreamCoordinator.swift)

/**
 * The Mac's half: target settings, the pipeline as it last started, and one
 * answer per decodable change. A change the Mac accepts moves the target at
 * once; a running pipeline that depends on it restarts after the answer.
 */
export class MacHost {
  constructor(vector, options = {}) {
    const {
      bitrate = 4_000_000,
      maxFPS = vector.fps,
      captureScale = vector.captureScale,
      bitrateChoices = QUALITY_PRESETS,
      choices = settingsChoices(),
      sendChoices = true,
      away = null,
      stream = null,
    } = options;
    this.vector = vector;
    this.config = { bitrate, maxFPS, captureScale };
    /** What this host really accepts: an older Mac's set is smaller than the presets. */
    this.bitrateChoices = bitrateChoices;
    /** What it advertises in kind 16's `choices`, when it sends them. */
    this.choices = choices;
    this.sendChoices = sendChoices;
    this.away = away;
    this.stream = stream ?? this.streamFor(this.config);
    /** Kind 16 payloads that follow the answer once the pipeline restarts. */
    this.restarts = [];
  }

  streamFor(config) {
    return streamAt(this.vector, config);
  }

  /** The kind 16 this host sends now: the target, and the pipeline as it last started. */
  settings({ answering = null, stream = this.stream } = {}) {
    return JSON.stringify(
      kind16({
        maxFPS: this.config.maxFPS,
        bitrate: this.config.bitrate,
        captureScale: this.config.captureScale,
        stream,
        answering,
        away: this.away,
        choices: this.sendChoices ? this.choices : null,
      }),
    );
  }

  /**
   * One kind 17 from the device: check each named field against the choices,
   * lay the accepted ones over the target, answer with the token, and queue
   * the post-restart state when the running pipeline depends on it.
   */
  receive(write) {
    const change = write.payload;
    let restartNeeded = false;
    for (const field of QUALITY_FIELDS) {
      const value = change[FIELD_KEY[field]];
      if (value === undefined) continue;
      // DeviceSettings.accepted: exact membership in the Mac's own choices.
      const offered = field === "bitrate" ? this.bitrateChoices : this.choices[field];
      if (!offered.includes(value)) continue;
      if (this.config[field] !== value) {
        this.config[field] = value;
        restartNeeded = true;
      }
    }
    const answer = this.settings({ answering: change.token });
    if (restartNeeded) {
      this.stream = this.streamFor(this.config);
      this.restarts.push(this.settings());
    }
    return answer;
  }

  /** The next kind 16 after a restart, or null when none waits. */
  takeRestart() {
    return this.restarts.shift() ?? null;
  }
}

// MARK: - Readback

/**
 * What the harness reads back from a model: the Mac's target, the running
 * line, and this device's pin and pending value.
 */
export function readback(model) {
  const state = model.hostSettings;
  return {
    target: {
      bitrate: state.bitrate,
      maxFPS: state.maxFPS,
      captureScale: state.captureScale,
    },
    running:
      state.stream === null
        ? null
        : {
            width: state.stream.width,
            height: state.stream.height,
            fps: state.stream.fps,
            mbps: state.stream.mbps,
          },
    pinned: {
      bitrate: model.pinned("bitrate"),
      maxFPS: model.pinned("maxFPS"),
      captureScale: model.pinned("captureScale"),
    },
    pending: {
      bitrate: model.pending("bitrate"),
      maxFPS: model.pending("maxFPS"),
      captureScale: model.pending("captureScale"),
    },
  };
}

/** One line for a failure message: "target High · 25 Mbps ... running 1512x980 ...". */
export function describeReadback(back) {
  const target = `${back.target.bitrate / 1_000_000} Mbps per 60 · ${back.target.maxFPS} fps · scale ${back.target.captureScale}`;
  const running =
    back.running === null
      ? "nothing running"
      : `${back.running.width}x${back.running.height} @ ${back.running.fps} fps · ${back.running.mbps} Mbps`;
  const pinned =
    QUALITY_FIELDS.filter((field) => back.pinned[field] !== null)
      .map((field) => `${field}=${back.pinned[field]}`)
      .join(" ") || "auto";
  const pending =
    QUALITY_FIELDS.filter((field) => back.pending[field] !== null)
      .map((field) => `${field}=${back.pending[field]}`)
      .join(" ") || "none";
  return `target ${target}; running ${running}; pinned ${pinned}; pending ${pending}`;
}
