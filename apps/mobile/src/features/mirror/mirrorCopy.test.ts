/**
 * Vectors for `describeCloseGuidance` and the foreign-route split: guided
 * closes pair the fixed title with one next step the route already offers,
 * and every other reason leaves the title standing alone.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  describeCloseGuidance,
  describeCloseReason,
  describeMicrophoneNotice,
  describeMirrorError,
  MAC_NOTE_LIMIT,
  mirrorStatusCopy,
  windowWaitReason,
} from "./mirrorCopy.ts";

describe("describeCloseGuidance", () => {
  test("pairs guided closes with the step the route already offers", () => {
    expect(describeCloseGuidance("macSleeping")).toBe("Wake the Mac, then Retry.");
    expect(describeCloseGuidance("networkLost")).toBe(
      "Check Wi-Fi or AppShare Network on both devices, then Retry.",
    );
    expect(describeCloseGuidance("timeout")).toBe("Try again.");
    expect(describeCloseGuidance("busy")).toBe("Try again in a little while.");
    expect(describeCloseGuidance("appBackgrounded")).toBe("Connect again to start sharing.");
  });

  test("leaves titles that need no step, or name their own, alone", () => {
    for (const reason of [
      "userDisconnected",
      "macQuit",
      "macRestarting",
      "removed",
      "pairingRequired",
      "updateRequired",
      "refused",
      "remoteAccessOff",
      "macLocked",
      "macSessionUnavailable",
      "moduleInactive",
      "moduleReplaced",
      "moduleDestroyed",
      "cancelled",
      "closed",
    ]) {
      expect(describeCloseGuidance(reason)).toBeNull();
      // Every guided-or-not reason still resolves a fixed title.
      expect(describeCloseReason(reason)).not.toBeNull();
    }
    expect(describeCloseGuidance(null)).toBeNull();
    expect(describeCloseReason("windowClosed")).toBe("The shared window closed.");
    expect(describeCloseReason("remoteAccessOff")).toBe("Remote Access is off on the Mac.");
    expect(describeCloseReason("futureReason")).toBe("The connection closed.");
  });

  test("splits the foreign route into a title and one action", () => {
    expect(mirrorStatusCopy.foreignMac()).toBe("This route opened a different Mac.");
    expect(mirrorStatusCopy.foreignMacGuidance()).toBe("Go back and open the right one.");
  });
});

describe("describeMirrorError", () => {
  test("shows the Mac's note for a refusal it explained, as one plain bounded line", () => {
    expect(describeMirrorError("notOfferedNote", "The video encoder stopped.")).toBe(
      "The video encoder stopped.",
    );
    // Control, zero-width and direction characters are data, not layout.
    expect(describeMirrorError("notOfferedNote", "  The\tMac\nsaid\u202E so  ")).toBe(
      "The Mac said so",
    );
    const long = "x".repeat(MAC_NOTE_LIMIT + 50);
    const bounded = describeMirrorError("notOfferedNote", long);
    expect(bounded).toHaveLength(MAC_NOTE_LIMIT);
    expect(bounded.endsWith("…")).toBe(true);
  });

  test("keeps the fixed copy when the Mac said nothing", () => {
    for (const note of [undefined, "", " \n\t "]) {
      expect(describeMirrorError("notOfferedNote", note)).toBe(
        "The Mac is not offering a mirror right now.",
      );
    }
    // Another code never renders its bridge message, however it reads.
    expect(describeMirrorError("notOffered", "raw bridge message")).toBe(
      "The Mac is not offering a mirror right now.",
    );
    expect(describeMirrorError("keyboardUnavailable", "raw bridge message")).toBe(
      "The keyboard didn’t open. Try again.",
    );
    expect(describeMirrorError("futureCode", "raw")).toBe("Something went wrong.");
  });
});

describe("describeMicrophoneNotice", () => {
  test("names each microphone fallback in one visible line", () => {
    expect(describeMicrophoneNotice("needsTrust")).toBe("The Mac needs microphone permission");
    expect(describeMicrophoneNotice("denied")).toBe("Microphone access was denied");
    expect(describeMicrophoneNotice("stopped")).toBe("This device's microphone stopped");
    expect(describeMicrophoneNotice("replaced")).toBe("Another device took the microphone");
    expect(describeMicrophoneNotice(null)).toBeNull();
  });
});

describe("control hold copy", () => {
  test.each([
    [
      "taken",
      mirrorStatusCopy.controlTaken,
      "Another device is using this Mac. Tap to take control.",
    ],
    ["taken chip", mirrorStatusCopy.controlTakenChip, "Another device has control"],
    [
      "stopped",
      mirrorStatusCopy.controlStopped,
      "Control is off on your Mac. Choose Allow Control there.",
    ],
    ["stopped chip", mirrorStatusCopy.controlStoppedChip, "Control is off"],
  ] as const)("%s renders its fixed line", (_name, read, expected) => {
    expect(read()).toBe(expected);
  });

  test("each chip is shorter than the full banner sentence", () => {
    for (const [chip, banner] of [
      [mirrorStatusCopy.controlTakenChip(), mirrorStatusCopy.controlTaken()],
      [mirrorStatusCopy.controlStoppedChip(), mirrorStatusCopy.controlStopped()],
    ] as const) {
      expect(chip).not.toBe(banner);
      expect(chip.length).toBeLessThan(banner.length);
    }
  });
});

describe("window wait copy", () => {
  test.each([
    ["Safari", "Safari is not sending a picture yet"],
    ["  Safari  ", "Safari is not sending a picture yet"],
    ["", "The window is not sending a picture yet"],
    [" \t ", "The window is not sending a picture yet"],
  ] as const)("windowWaitingNoPicture(%j) names the window or falls back", (app, title) => {
    expect(mirrorStatusCopy.windowWaitingNoPicture(app)).toBe(title);
  });

  test.each([
    ["Safari", "Safari is hidden on the Mac."],
    ["  Safari  ", "Safari is hidden on the Mac."],
    ["", "The app is hidden on the Mac."],
    [" \t ", "The app is hidden on the Mac."],
  ] as const)("windowWaitingAppHidden(%j) names the app or falls back", (app, title) => {
    expect(mirrorStatusCopy.windowWaitingAppHidden(app)).toBe(title);
  });

  test.each([
    ["minimized", "Safari", "The window is minimized on the Mac."],
    ["otherSpace", "Safari", "The window is on another Space on the Mac."],
    ["appHidden", "Safari", "Safari is hidden on the Mac."],
    ["appHidden", "", "The app is hidden on the Mac."],
  ] as const)(
    "windowWaitReason(%s) renders fixed copy, never the raw code",
    (reason, app, title) => {
      const line = windowWaitReason(reason, app);
      expect(line).toBe(title);
      expect(line).not.toBe(reason);
      expect(line).not.toContain("otherSpace");
      expect(line).not.toContain("appHidden");
    },
  );
});
