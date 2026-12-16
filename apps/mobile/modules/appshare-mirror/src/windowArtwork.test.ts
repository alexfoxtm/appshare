/**
 * Window artwork sharing: the Mac sends one icon for the first window of an app
 * name, so every row with an equal app name draws it, and no other app does.
 */

import { describe, expect, it } from "vite-plus/test";

import type { WindowArtwork, WindowChoice } from "./types.ts";
import { windowArtworkUri } from "./windowArtwork.ts";

function artwork(choiceId: string, uri = "data:image/png;base64,iVBORw0KGgo="): WindowArtwork {
  return { offerId: "10000000-0000-4000-8000-000000000001", choiceId, kind: "icon", uri };
}

function choice(id: string, app: string): WindowChoice {
  return { id, app, title: app, kind: "window" };
}

describe("windowArtworkUri", () => {
  const choices = [choice("a1", "Safari"), choice("a2", "Safari"), choice("b1", "Notes")];

  it.each([
    // one icon is shared by every row of the same app name, wherever it was sent
    { name: "first row", icons: [artwork("a1", "safari")], row: 0, uri: "safari" },
    { name: "second row of the app", icons: [artwork("a1", "safari")], row: 1, uri: "safari" },
    { name: "icon sent for the second row", icons: [artwork("a2", "second")], row: 0, uri: "second" },
    // no icon, or one for a different app, draws nothing
    { name: "no icon", icons: [], row: 0, uri: undefined },
    { name: "other app's icon", icons: [artwork("a1")], row: 2, uri: undefined },
  ])("$name -> $uri", ({ icons, row, uri }) => {
    expect(windowArtworkUri(icons, choices, choices[row]!)).toBe(uri);
  });
});
