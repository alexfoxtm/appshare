/**
 * Window artwork sharing: the Mac sends one icon for the first window of an app
 * name, so every row with an equal app name draws it, and no other app does.
 */

import { describe, expect, it } from "vite-plus/test";

import type { WindowArtwork, WindowChoice } from "./types.ts";
import { windowArtworkUri, windowStillUri } from "./windowArtwork.ts";

function artwork(choiceId: string, uri = "data:image/png;base64,iVBORw0KGgo="): WindowArtwork {
  return { offerId: "10000000-0000-4000-8000-000000000001", choiceId, kind: "icon", uri };
}

function still(choiceId: string, uri = "data:image/jpeg;base64,/9j/4AAQ"): WindowArtwork {
  return { offerId: "10000000-0000-4000-8000-000000000001", choiceId, kind: "still", uri };
}

function choice(id: string, app: string): WindowChoice {
  return { id, app, title: app, kind: "window" };
}

describe("windowArtworkUri", () => {
  it("shares one icon across every row with an equal app name", () => {
    const choices = [choice("a1", "Safari"), choice("a2", "Safari"), choice("b1", "Notes")];
    const icons = [artwork("a1", "safari")];
    expect(windowArtworkUri(icons, choices, choices[0]!)).toBe("safari");
    expect(windowArtworkUri(icons, choices, choices[1]!)).toBe("safari");
    expect(windowArtworkUri(icons, choices, choices[2]!)).toBeUndefined();
  });

  it("keeps the symbol when no icon was sent", () => {
    const choices = [choice("a1", "Safari")];
    expect(windowArtworkUri([], choices, choices[0]!)).toBeUndefined();
  });

  it("never lends an icon to a different app", () => {
    const choices = [choice("a1", "Safari"), choice("b1", "Notes")];
    expect(windowArtworkUri([artwork("a1")], choices, choices[1]!)).toBeUndefined();
  });

  it("finds an icon sent for any row of the app, not only the first", () => {
    const choices = [choice("a1", "Safari"), choice("a2", "Safari")];
    expect(windowArtworkUri([artwork("a2", "second")], choices, choices[0]!)).toBe("second");
  });

  it("never lends an icon as a still, and a still as an icon", () => {
    const choices = [choice("a1", "Safari"), choice("a2", "Safari")];
    expect(windowArtworkUri([still("a1", "still-a1")], choices, choices[0]!)).toBeUndefined();
    expect(windowStillUri([artwork("a1", "icon-a1")], choices[0]!)).toBeUndefined();
  });

  it("draws a still only in its own row", () => {
    const choices = [choice("a1", "Safari"), choice("a2", "Safari")];
    const held = [still("a1", "still-a1")];
    expect(windowStillUri(held, choices[0]!)).toBe("still-a1");
    expect(windowStillUri(held, choices[1]!)).toBeUndefined();
  });

  it("keeps an icon and a still for the same row side by side", () => {
    const choices = [choice("a1", "Safari")];
    const held = [artwork("a1", "icon-a1"), still("a1", "still-a1")];
    expect(windowArtworkUri(held, choices, choices[0]!)).toBe("icon-a1");
    expect(windowStillUri(held, choices[0]!)).toBe("still-a1");
  });
});
