/**
 * The phone microphone priority rules: the first order entry with a connected
 * input wins, a listed device is never taken by its own kind row, remembering
 * a microphone is copy-on-write, and a missing kind row lands next to its
 * devices. A regression here silently sends the wrong microphone to the Mac.
 */

import { describe, expect, it } from "vite-plus/test";

import {
  microphoneEntryKey,
  microphoneOrder,
  preferredMicrophoneInput,
  rememberMicrophones,
  type MicrophoneEntry,
} from "./microphonePriority";

const usb = (uid = "usb-1", name = "USB mic") => ({ uid, name, type: "USBAudio" }) as const;
const jack = (uid = "jack-1", name = "Jack mic") =>
  ({ uid, name, type: "MicrophoneWired" }) as const;
const headset = (uid = "bt-1", name = "Headset") => ({ uid, name, type: "BluetoothHFP" }) as const;

describe("preferredMicrophoneInput", () => {
  it("takes the first order entry that has a connected input", () => {
    const inputs = [usb(), headset()];
    expect(preferredMicrophoneInput(inputs, [{ kind: "bluetooth" }, { kind: "wired" }])).toBe(
      inputs[1],
    );
    expect(preferredMicrophoneInput(inputs, [{ kind: "wired" }, { kind: "bluetooth" }])).toBe(
      inputs[0],
    );
  });

  it("matches an unlisted input of a listed kind by the kind row", () => {
    const input = headset("bt-2");
    expect(preferredMicrophoneInput([input], [{ kind: "bluetooth" }])).toBe(input);
  });

  it("never lets a kind row take a uid that a device row lists", () => {
    const order: MicrophoneEntry[] = [
      { kind: "wired" },
      { kind: "wired", uid: "usb-1", name: "USB mic" },
    ];
    // The kind row skips usb-1 because the device row claims it, and takes the
    // next wired input instead.
    expect(preferredMicrophoneInput([usb(), jack()], order)).toEqual(jack());
    // With only the listed device connected, its own row still selects it.
    expect(preferredMicrophoneInput([usb()], order)).toEqual(usb());
  });

  it("matches a device row by its uid, not by its kind", () => {
    const order: MicrophoneEntry[] = [{ kind: "wired", uid: "usb-1", name: "USB mic" }];
    expect(preferredMicrophoneInput([jack(), usb()], order)).toEqual(usb());
  });

  it("falls back to the system default when nothing in the order is connected", () => {
    expect(preferredMicrophoneInput([], [{ kind: "wired" }, { kind: "bluetooth" }])).toBeNull();
    expect(
      preferredMicrophoneInput([{ uid: "hdmi", name: "HDMI", type: "HDMI" }], [{ kind: "wired" }]),
    ).toBeNull();
    expect(
      preferredMicrophoneInput(
        [{ uid: "car", name: "Car", type: "CarAudio" }],
        [{ kind: "builtIn" }],
      ),
    ).toBeNull();
  });
});

describe("rememberMicrophones", () => {
  it("adds a new device just before its kind row", () => {
    const order: MicrophoneEntry[] = [{ kind: "wired" }, { kind: "bluetooth" }];
    expect(rememberMicrophones(order, [usb()])).toEqual([
      { kind: "wired", uid: "usb-1", name: "USB mic" },
      { kind: "wired" },
      { kind: "bluetooth" },
    ]);
    // Copy-on-write: the caller's order is untouched.
    expect(order).toEqual([{ kind: "wired" }, { kind: "bluetooth" }]);
  });

  it("appends a new device when its kind has no row", () => {
    expect(rememberMicrophones([{ kind: "bluetooth" }], [usb()])).toEqual([
      { kind: "bluetooth" },
      { kind: "wired", uid: "usb-1", name: "USB mic" },
    ]);
  });

  it("replaces a renamed device in place", () => {
    const order: MicrophoneEntry[] = [
      { kind: "bluetooth" },
      { kind: "wired", uid: "usb-1", name: "Old name" },
    ];
    expect(
      rememberMicrophones(order, [{ uid: "usb-1", name: "New name", type: "USBAudio" }]),
    ).toEqual([{ kind: "bluetooth" }, { kind: "wired", uid: "usb-1", name: "New name" }]);
  });

  it("returns the same order when nothing changed", () => {
    const order: MicrophoneEntry[] = [{ kind: "wired", uid: "usb-1", name: "USB mic" }];
    expect(rememberMicrophones(order, [usb()])).toBe(order);
    expect(rememberMicrophones(order, [])).toBe(order);
  });

  it("ignores port types that are not device kinds", () => {
    const order: MicrophoneEntry[] = [{ kind: "wired" }];
    expect(
      rememberMicrophones(order, [
        { uid: "builtin", name: "Phone mic", type: "MicrophoneBuiltIn" },
        { uid: "car", name: "Car", type: "CarAudio" },
        { uid: "other", name: "Other", type: "HDMI" },
      ]),
    ).toBe(order);
  });
});

describe("microphoneOrder", () => {
  it("appends every kind when nothing is remembered", () => {
    expect(microphoneOrder()).toEqual([
      { kind: "wired" },
      { kind: "bluetooth" },
      { kind: "builtIn" },
      { kind: "carPlay" },
    ]);
    expect(microphoneOrder([], "android")).toEqual([
      { kind: "wired" },
      { kind: "bluetooth" },
      { kind: "builtIn" },
    ]);
  });

  it("keeps remembered devices and puts the kind row after the last one", () => {
    const devices: MicrophoneEntry[] = [
      { kind: "wired", uid: "usb-1", name: "USB 1" },
      { kind: "wired", uid: "usb-2", name: "USB 2" },
    ];
    expect(microphoneOrder(devices)).toEqual([
      ...devices,
      { kind: "wired" },
      { kind: "bluetooth" },
      { kind: "builtIn" },
      { kind: "carPlay" },
    ]);
  });

  it("puts a missing kind before the first higher-ranked kind", () => {
    expect(microphoneOrder([{ kind: "bluetooth" }])).toEqual([
      { kind: "wired" },
      { kind: "bluetooth" },
      { kind: "builtIn" },
      { kind: "carPlay" },
    ]);
  });

  it("drops a saved kind the platform does not offer", () => {
    expect(microphoneOrder([{ kind: "carPlay" }], "android")).toEqual([
      { kind: "wired" },
      { kind: "bluetooth" },
      { kind: "builtIn" },
    ]);
  });

  it("never duplicates a kind key", () => {
    const order = microphoneOrder([
      { kind: "wired" },
      { kind: "wired" },
      { kind: "builtIn", uid: "speaker", name: "Speaker" },
    ]);
    const keys = order.map(microphoneEntryKey);
    expect(new Set(keys).size).toBe(order.length);
    // builtIn is not a device kind, so its saved device collapses to the row.
    expect(order.some((entry) => "uid" in entry)).toBe(false);
  });
});
