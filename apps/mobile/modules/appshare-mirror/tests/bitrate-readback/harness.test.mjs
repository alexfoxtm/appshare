/**
 * The bitrate readback harness: native-shaped kind 16 in, the running stream
 * read back before and after each preset change at 60/120 fps and both capture
 * scales. The visible sharpness proof needs the Galaxy (README.md).
 */

import { describe, expect, it } from "vite-plus/test";

import {
  PRESETS,
  VECTORS,
  WINDOW_POINTS,
  awayQuality,
  encoderTargetMbps,
  evenPixels,
  kind16Text,
  settingsChoices,
  streamAt,
} from "./fixtures.mjs";
import {
  MacHost,
  MirrorQualityModel,
  describeReadback,
  parseKind16,
  readback,
} from "./native-model.mjs";

/** One Mac at one vector, and the device session listening to it. */
function open(vector, hostOptions = {}) {
  const host = new MacHost(vector, hostOptions);
  const model = new MirrorQualityModel();
  const seen = model.receive(host.settings());
  expect(seen).toEqual({ accepted: true, answered: false });
  return { host, model };
}

/** Deliver every kind 16 the host queued after a restart. */
function restart(host, model) {
  let next;
  while ((next = host.takeRestart()) !== null) {
    expect(model.receive(next).accepted).toBe(true);
  }
}

/** Send one change, deliver the Mac's answer, and wait for it to settle. */
async function pick({ host, model }, field, value) {
  const changing = model.change(field, value);
  const write = model.writes.at(-1);
  expect(write.field).toBe(field);
  const answer = host.receive(write);
  expect(model.receive(answer).answered).toBe(true);
  const settled = await changing;
  return { settled, write, answer };
}

/** Pin one bitrate from Auto, then let its restart run. */
async function pin({ host, model }, value) {
  const { settled } = await pick({ host, model }, "bitrate", value);
  expect(settled.applied).toBe(true);
  restart(host, model);
}

/**
 * The whole readback, asserted exactly. `running*` names what the encoder still
 * runs while the target has already moved (the answer before the restart).
 */
function expectBack(
  model,
  vector,
  {
    bitrate,
    maxFPS = vector.fps,
    captureScale = vector.captureScale,
    runningBitrate = bitrate,
    runningFPS = Math.min(maxFPS, vector.fps),
    runningCaptureScale = captureScale,
    pinnedBitrate = null,
    pinnedMaxFPS = null,
    pinnedCaptureScale = null,
    pendingBitrate = null,
  },
) {
  const running = streamAt(vector, {
    bitrate: runningBitrate,
    maxFPS: runningFPS,
    captureScale: runningCaptureScale,
  });
  const back = readback(model);
  expect(back, describeReadback(back)).toEqual({
    target: { bitrate, maxFPS, captureScale },
    running: { width: running.width, height: running.height, fps: running.fps, mbps: running.mbps },
    pinned: { bitrate: pinnedBitrate, maxFPS: pinnedMaxFPS, captureScale: pinnedCaptureScale },
    pending: { bitrate: pendingBitrate, maxFPS: null, captureScale: null },
  });
}

describe.each(VECTORS)("$id", (vector) => {
  it("reads the target and the running line out of the first kind 16", () => {
    const { model } = open(vector);
    expectBack(model, vector, { bitrate: PRESETS.low });
    // The running line is the pipeline, not the menu: its rate is the panel's.
    expect(readback(model).running.fps).toBe(vector.fps);
    expect(readback(model).running.width).toBe(
      evenPixels(WINDOW_POINTS.width * vector.captureScale),
    );
    expect(readback(model).running.height).toBe(
      evenPixels(WINDOW_POINTS.height * vector.captureScale),
    );
  });

  it("Low -> High raises the target, then the running line on the restart", async () => {
    const rig = open(vector);
    expectBack(rig.model, vector, { bitrate: PRESETS.low });

    const changing = rig.model.change("bitrate", PRESETS.high);
    const write = rig.model.writes.at(-1);
    // Only the named field rides: no share, display, rate or scale request.
    expect(write.payload).toEqual({ token: write.token, bitrate: PRESETS.high });
    expect(Object.keys(write.payload).sort()).toEqual(["bitrate", "token"]);
    // The UI shows the asked value while it waits.
    expect(rig.model.pending("bitrate")).toBe(PRESETS.high);

    // The Mac's answer moves the target at once; the encoder has not restarted.
    const answer = rig.host.receive(write);
    expect(rig.model.receive(answer).answered).toBe(true);
    const settled = await changing;
    expect(settled.applied).toBe(true);
    expectBack(rig.model, vector, {
      bitrate: PRESETS.high,
      runningBitrate: PRESETS.low,
      pinnedBitrate: PRESETS.high,
    });

    // The restart is the running line's readback.
    restart(rig.host, rig.model);
    expectBack(rig.model, vector, { bitrate: PRESETS.high, pinnedBitrate: PRESETS.high });
    // Bitrate alone: the rate and the encoded size did not move.
    expect(readback(rig.model).running.fps).toBe(vector.fps);
    expect(readback(rig.model).target.captureScale).toBe(vector.captureScale);
  });

  it("a refusal keeps the target, the running line and the kept preset", async () => {
    // An older Mac that predates Ultra and Extreme, and does not advertise
    // its choices: the device falls back to its own list and asks anyway.
    const rig = open(vector, {
      sendChoices: false,
      bitrateChoices: [PRESETS.low, PRESETS.efficient, PRESETS.balanced, PRESETS.high, PRESETS.pro],
    });
    await pin(rig, PRESETS.high);
    expectBack(rig.model, vector, { bitrate: PRESETS.high, pinnedBitrate: PRESETS.high });

    const changing = rig.model.change("bitrate", PRESETS.extreme);
    const write = rig.model.writes.at(-1);
    expect(write.payload.bitrate).toBe(PRESETS.extreme);
    const answer = rig.host.receive(write);
    expect(rig.model.receive(answer).answered).toBe(true);
    const settled = await changing;
    expect(settled.applied).toBe(false);
    expect(settled.settings.bitrate).toBe(PRESETS.high);

    // Nothing moved: not the target, not the line, not the pin.
    expectBack(rig.model, vector, { bitrate: PRESETS.high, pinnedBitrate: PRESETS.high });
    expect(rig.host.takeRestart()).toBeNull();
  });

  it("Auto restores the value before the pin, target first and line after", async () => {
    const rig = open(vector);
    await pin(rig, PRESETS.high);
    expectBack(rig.model, vector, { bitrate: PRESETS.high, pinnedBitrate: PRESETS.high });

    const automatic = rig.model.change("bitrate", null);
    const write = rig.model.writes.at(-1);
    expect(write.payload).toEqual({ token: write.token, bitrate: PRESETS.low });

    const answer = rig.host.receive(write);
    expect(rig.model.receive(answer).answered).toBe(true);
    const settled = await automatic;
    expect(settled.applied).toBe(true);
    expect(settled.automatic).toBe(true);
    // The pin stands until the Mac answers the restore itself; then it clears.
    expectBack(rig.model, vector, {
      bitrate: PRESETS.low,
      runningBitrate: PRESETS.high,
    });

    restart(rig.host, rig.model);
    expectBack(rig.model, vector, { bitrate: PRESETS.low });
  });

  it("a capture scale change moves the encoded size, not the rate or bitrate", async () => {
    const rig = open(vector);
    const other = vector.captureScale === 2 ? 1 : 2;
    const { settled } = await pick(rig, "captureScale", other);
    expect(settled.applied).toBe(true);
    // The target moved; the picture still runs at the old scale until restart.
    expectBack(rig.model, vector, {
      bitrate: PRESETS.low,
      captureScale: other,
      runningCaptureScale: vector.captureScale,
      pinnedCaptureScale: other,
    });
    restart(rig.host, rig.model);
    const back = readback(rig.model);
    expect(back.target.captureScale).toBe(other);
    expect(back.running.width).toBe(evenPixels(WINDOW_POINTS.width * other));
    expect(back.running.height).toBe(evenPixels(WINDOW_POINTS.height * other));
    expect(back.running.fps).toBe(vector.fps);
    expect(back.running.mbps).toBe(PRESETS.low / 1_000_000);
  });
});

describe("frame rate", () => {
  it("the ceiling moves; the running rate only as the panel takes it", async () => {
    for (const vector of VECTORS) {
      // Both links start with the Mac's ceiling at 60.
      const rig = open(vector, { maxFPS: 60 });
      const before = readback(rig.model).running;
      expect(before.fps).toBe(Math.min(60, vector.fps));

      const { settled } = await pick(rig, "maxFPS", 120);
      expect(settled.applied).toBe(true);
      expect(readback(rig.model).target.maxFPS).toBe(120);
      // The answer is not the line: the encoder restarts after it.
      expect(readback(rig.model).running.fps).toBe(before.fps);
      restart(rig.host, rig.model);

      const after = readback(rig.model).running;
      // A 60 Hz panel still gets 60; a 120 Hz one gets 120. The published
      // Mbps is the preset either way; only the encoder target scales.
      expect(after.fps).toBe(vector.fps);
      expect(after.mbps).toBe(PRESETS.low / 1_000_000);
      expect(encoderTargetMbps(PRESETS.low, after.fps)).toBe(after.fps === 120 ? 8 : 4);
      expect(after.width).toBe(before.width);
      expect(after.height).toBe(before.height);
    }
  });

  it("kind 16 publishes the preset; the encoder target scales with the rate", async () => {
    for (const vector of VECTORS) {
      const rig = open(vector);
      // Low: the line says 4 at either rate, the encoder gets 4 or 8.
      expect(readback(rig.model).running.mbps).toBe(4);
      expect(encoderTargetMbps(PRESETS.low, vector.fps)).toBe(vector.fps === 120 ? 8 : 4);
      await pin(rig, PRESETS.high);
      // High: the line says 25 at either rate, the encoder gets 25 or 50.
      expect(readback(rig.model).running.mbps).toBe(25);
      expect(encoderTargetMbps(PRESETS.high, vector.fps)).toBe(vector.fps === 120 ? 50 : 25);
      if (vector.fps === 120) {
        expect(readback(rig.model).running.mbps).not.toBe(encoderTargetMbps(PRESETS.high, 120));
      }
    }
  });
});

describe("the native rules around a change", () => {
  it("a malformed kind 16 is ignored whole", () => {
    const vector = VECTORS[0];
    const { model } = open(vector);
    const before = readback(model);
    for (const bad of [
      `{"settings":{"maxFPS":60,"bitrate":"15000000","captureScale":2}}`,
      `{"settings":{"maxFPS":60,"bitrate":15000000.5,"captureScale":2}}`,
      `{"settings":{"maxFPS":60,"captureScale":2}}`,
      `{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":0}}`,
      `{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"answering":"7"}`,
      `not json`,
    ]) {
      expect(parseKind16(bad)).toBeNull();
      expect(model.receive(bad)).toEqual({ accepted: false, answered: false });
      expect(readback(model)).toEqual(before);
    }
    // The same payload with the right types is read, unknown fields and all.
    expect(
      model.receive(
        kind16Text({
          bitrate: PRESETS.balanced,
          stream: streamAt(vector, {
            bitrate: PRESETS.balanced,
            maxFPS: vector.fps,
            captureScale: vector.captureScale,
          }),
        }),
      ).accepted,
    ).toBe(true);
    expect(readback(model).target.bitrate).toBe(PRESETS.balanced);
  });

  it("a plain host update retires the pin, so Auto writes nothing", async () => {
    const vector = VECTORS[0];
    const rig = open(vector);
    await pin(rig, PRESETS.high);
    // The Mac's own user moves it: the pin no longer names what runs.
    rig.model.receive(
      kind16Text({
        bitrate: PRESETS.ultra,
        maxFPS: vector.fps,
        captureScale: vector.captureScale,
        stream: streamAt(vector, {
          bitrate: PRESETS.ultra,
          maxFPS: vector.fps,
          captureScale: vector.captureScale,
        }),
      }),
    );
    expect(readback(rig.model).pinned.bitrate).toBeNull();
    const writes = rig.model.writes.length;
    const automatic = await rig.model.change("bitrate", null);
    expect(automatic.applied).toBe(true);
    expect(rig.model.writes.length).toBe(writes);
    expect(readback(rig.model).target.bitrate).toBe(PRESETS.ultra);
  });

  it("a pin in another home/away domain is retired, not restored", async () => {
    const vector = VECTORS[0];
    const rig = open(vector);
    await pin(rig, PRESETS.high);
    rig.model.receive(
      kind16Text({
        bitrate: PRESETS.high,
        maxFPS: vector.fps,
        captureScale: vector.captureScale,
        stream: streamAt(vector, {
          bitrate: PRESETS.high,
          maxFPS: vector.fps,
          captureScale: vector.captureScale,
        }),
        away: awayQuality({ thisConnectionAway: true }),
      }),
    );
    expect(readback(rig.model).pinned.bitrate).toBeNull();
    const writes = rig.model.writes.length;
    await rig.model.change("bitrate", null);
    expect(rig.model.writes.length).toBe(writes);
  });

  it("only the answer carrying the change's token settles it", async () => {
    const vector = VECTORS[0];
    const rig = open(vector);
    const changing = rig.model.change("bitrate", PRESETS.high);
    const write = rig.model.writes.at(-1);
    // The Mac takes the change; its answer waits behind a plain update.
    const answer = rig.host.receive(write);

    // Another kind 16 carrying another token is a plain update: it moves the
    // Mac's value but settles nothing, and the waiting restore is no longer safe.
    expect(
      rig.model.receive(
        kind16Text({
          bitrate: PRESETS.balanced,
          maxFPS: vector.fps,
          captureScale: vector.captureScale,
          stream: streamAt(vector, {
            bitrate: PRESETS.balanced,
            maxFPS: vector.fps,
            captureScale: vector.captureScale,
          }),
          answering: write.token + 1,
        }),
      ).answered,
    ).toBe(false);
    expect(rig.model.pending("bitrate")).toBe(PRESETS.high);
    expect(rig.model.waiter.restore).toBeNull();

    // Only the waiting change's own answer resolves it.
    expect(rig.model.receive(answer).answered).toBe(true);
    const settled = await changing;
    expect(settled.applied).toBe(true);
    expect(readback(rig.model).pinned.bitrate).toBe(PRESETS.high);
  });

  it("a value the Mac does not offer is refused before any write", async () => {
    const vector = VECTORS[0];
    const { model } = open(vector);
    await expect(model.change("bitrate", 12_000_000)).rejects.toMatchObject({ code: "notOffered" });
    await expect(model.change("maxFPS", 30)).rejects.toMatchObject({ code: "notOffered" });
    await expect(model.change("captureScale", 1.5)).rejects.toMatchObject({ code: "notOffered" });
    expect(model.writes).toEqual([]);
  });

  it("one change at a time", async () => {
    const vector = VECTORS[0];
    const rig = open(vector);
    const first = rig.model.change("bitrate", PRESETS.high);
    await expect(rig.model.change("maxFPS", 120)).rejects.toMatchObject({ code: "busy" });
    const write = rig.model.writes.at(-1);
    rig.model.receive(rig.host.receive(write));
    expect((await first).applied).toBe(true);
  });

  it("no kind 16 yet is not connected", async () => {
    const model = new MirrorQualityModel();
    await expect(model.change("bitrate", PRESETS.high)).rejects.toMatchObject({
      code: "notConnected",
    });
  });

  it("offers the Mac's own choices when it sends them, not this build's copy", async () => {
    const vector = VECTORS[0];
    const { model } = open(vector, {
      choices: settingsChoices({
        maxFPS: [30, 60],
        captureScale: [1.5, 1],
        bitrate: [PRESETS.low, PRESETS.balanced],
      }),
    });
    const snapshot = model.snapshot();
    expect(snapshot.maxFPSChoices).toEqual([30, 60]);
    expect(snapshot.captureScaleChoices).toEqual([1.5, 1]);
    expect(snapshot.presets).toEqual([PRESETS.low, PRESETS.balanced]);
    // The gate is the Mac's list: High is in this build's copy but not here.
    await expect(model.change("bitrate", PRESETS.high)).rejects.toMatchObject({
      code: "notOffered",
    });
  });
});
