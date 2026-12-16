/**
 * Vectors for `describeCloseGuidance` and the foreign-route split: guided
 * closes pair the fixed title with one next step the route already offers,
 * and every other reason leaves the title standing alone.
 */

import { describe, expect, test } from "vite-plus/test";

import type { MessageResolver } from "../../i18n/messages.ts";
import {
  describeCloseGuidance,
  describeCloseReason,
  describeShareEndReason,
  mirrorStatusCopy,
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
    expect(describeCloseReason("futureReason")).toBe("The connection closed.");
  });

  test("resolves through the resolver it is given, not the module one", () => {
    // An open Mirror gets a new resolver on a language switch; a memoized
    // call keyed on its inputs alone would keep the old language.
    const resolve: MessageResolver = () => "RESOLVED";
    expect(describeCloseReason("macSleeping", resolve)).toBe("RESOLVED");
    expect(describeCloseGuidance("macSleeping", resolve)).toBe("RESOLVED");
    expect(describeShareEndReason("stopped", resolve)).toBe("RESOLVED");
    expect(mirrorStatusCopy.foreignMac(resolve)).toBe("RESOLVED");
  });

  test("splits the foreign route into a title and one action", () => {
    expect(mirrorStatusCopy.foreignMac()).toBe("This route opened a different Mac.");
    expect(mirrorStatusCopy.foreignMacGuidance()).toBe("Go back and open the right one.");
  });
});
