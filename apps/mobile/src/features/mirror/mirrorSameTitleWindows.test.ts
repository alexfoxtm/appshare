/**
 * Issue 112 on the phone side: two windows of one app with the same title stay
 * two rows. Each keeps its own still and its own choice id, so a tap (and a
 * retry reload that re-lists them) never reaches the other window.
 */

import { expect, it } from "vite-plus/test";

import type { WindowArtwork, WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";
import { windowStillUri } from "../../../modules/appshare-mirror/src/windowArtwork.ts";
import { visibleWindowRows, windowChooserRows } from "./mirrorWindowFilter.ts";

const OFFER = "10000000-0000-4000-8000-000000000001";

function win(id: string, app: string, title: string): WindowChoice {
  return { id, app, title, kind: "window" };
}

function still(choiceId: string, uri: string): WindowArtwork {
  return { offerId: OFFER, choiceId, kind: "still", uri };
}

const TITLE = "user — -zsh — 80×24";
const choices = [win("t1", "Terminal", TITLE), win("t2", "Terminal", TITLE)];

it("gives each same-titled window its own still", () => {
  const held = [still("t1", "still-one"), still("t2", "still-two")];
  expect(windowStillUri(held, choices[0]!)).toBe("still-one");
  expect(windowStillUri(held, choices[1]!)).toBe("still-two");
});

it("draws no still for a window whose own still has not arrived", () => {
  const held = [still("t1", "still-one")];
  expect(windowStillUri(held, choices[1]!)).toBeUndefined();
});

it("keeps one row per window, numbered, each carrying its own choice id", () => {
  const rows = windowChooserRows(choices);
  expect(rows.map((row) => row.choice.id)).toEqual(["t1", "t2"]);
  expect(rows.map((row) => row.title)).toEqual([TITLE, `${TITLE} · 2`]);
});

it("keeps the second window's id when search narrows the list", () => {
  const rows = windowChooserRows(choices);
  const shown = visibleWindowRows(rows, { query: "zsh", app: "Terminal" });
  expect(shown.map((row) => row.choice.id)).toEqual(["t1", "t2"]);
  expect(shown[1]!.title).toBe(`${TITLE} · 2`);
});

it("maps a re-listed same-titled pair by the new ids, not by title", () => {
  const relisted = [win("n1", "Terminal", TITLE), win("n2", "Terminal", TITLE)];
  const held = [still("t1", "old-one"), still("n2", "new-two")];
  expect(windowStillUri(held, relisted[0]!)).toBeUndefined();
  expect(windowStillUri(held, relisted[1]!)).toBe("new-two");
});
