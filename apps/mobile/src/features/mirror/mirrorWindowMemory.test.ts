import { afterEach, expect, it } from "vite-plus/test";

import type { WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";
import { forgetWindow, matchWindow, recallWindow, rememberWindow } from "./mirrorWindowMemory.ts";

function choice(id: string, app: string, title = "", kind: WindowChoice["kind"] = "window") {
  return { id, app, title, kind } satisfies WindowChoice;
}

afterEach(() => forgetWindow("mac-a"));

it("keeps one window per Mac and replaces it on the next share", () => {
  expect(recallWindow("mac-a")).toBeNull();
  rememberWindow("mac-a", choice("w1", "Safari", "Apple"));
  expect(recallWindow("mac-a")).toMatchObject({ choiceId: "w1", app: "Safari", title: "Apple" });
  rememberWindow("mac-a", choice("w2", "Notes", "Todo"));
  expect(recallWindow("mac-a")).toMatchObject({ choiceId: "w2", app: "Notes" });
  expect(recallWindow("mac-b")).toBeNull();
});

it("refuses an empty Mac or choice instead of remembering nothing useful", () => {
  expect(rememberWindow("", choice("w1", "Safari"))).toBeNull();
  expect(rememberWindow("mac-a", choice(" ", "Safari"))).toBeNull();
  expect(rememberWindow("mac-a", choice("w1", "  "))).toBeNull();
  expect(recallWindow("mac-a")).toBeNull();
});

it("keeps the earlier window when a later remember is refused", () => {
  const kept = rememberWindow("mac-a", choice("w1", "Safari", "Apple"))!;
  expect(rememberWindow("mac-a", choice(" ", "Notes", "Todo"))).toBeNull();
  expect(rememberWindow("", choice("w2", "Notes", "Todo"))).toBeNull();
  expect(recallWindow("mac-a")).toBe(kept);
});

it.each([
  {
    name: "padded app and title are trimmed on both sides",
    remembered: choice("w1", " Safari ", " Apple "),
    offered: choice("w2", " Safari ", " Apple "),
    stored: { app: "Safari", title: "Apple" },
    expected: "found",
  },
  {
    name: "an empty title falls back to the app name",
    remembered: choice("w1", "Safari", ""),
    offered: choice("w2", "Safari", ""),
    stored: { app: "Safari", title: "" },
    expected: "found",
  },
  {
    name: "an empty title never matches a titled window of the same app",
    remembered: choice("w1", "Safari", ""),
    offered: choice("w2", "Safari", "Apple"),
    stored: { app: "Safari", title: "" },
    expected: "missing",
  },
])("matches by $name", ({ remembered, offered, stored, expected }) => {
  const storedWindow = rememberWindow("mac-a", remembered)!;
  expect(storedWindow).toMatchObject(stored);
  expect(matchWindow(storedWindow, [offered])).toEqual(
    expected === "found" ? { kind: "found", choice: offered } : { kind: expected },
  );
});

it("matches by app and title, not by an id repeated under another name", () => {
  const remembered = rememberWindow("mac-a", choice("w2", "Safari", "Apple"))!;
  expect(
    matchWindow(remembered, [choice("w1", "Safari", "Apple"), choice("w2", "Safari", "Other")]),
  ).toEqual({ kind: "found", choice: choice("w1", "Safari", "Apple") });
  expect(matchWindow(remembered, [choice("w2", "Safari", "Other")])).toEqual({ kind: "missing" });
});

it("never lets a repeated id settle two same-named rows", () => {
  const remembered = rememberWindow("mac-a", choice("w2", "Safari", "Apple"))!;
  expect(
    matchWindow(remembered, [choice("w1", "Safari", "Apple"), choice("w2", "Safari", "Apple")]),
  ).toEqual({ kind: "ambiguous" });
});

it("falls back to one unique app and title, never two same-titled windows", () => {
  const remembered = rememberWindow("mac-a", choice("gone", "Safari", "Apple"))!;
  expect(
    matchWindow(remembered, [choice("a", "Safari", "Apple"), choice("b", "Notes")]),
  ).toMatchObject({ kind: "found", choice: { id: "a" } });
  expect(
    matchWindow(remembered, [choice("a", "Safari", "Apple"), choice("b", "Safari", "Apple")]),
  ).toEqual({ kind: "ambiguous" });
});

it("names a missing window when the offer no longer has it", () => {
  const remembered = rememberWindow("mac-a", choice("gone", "Safari", "Apple"))!;
  expect(matchWindow(remembered, [choice("b", "Notes", "Todo")])).toEqual({ kind: "missing" });
  expect(matchWindow(remembered, [])).toEqual({ kind: "missing" });
});

it("never matches a row that cannot be shared as a window", () => {
  const remembered = rememberWindow("mac-a", choice("gone", "Safari", "Apple"))!;
  expect(matchWindow(remembered, [choice("a", "Safari", "Apple", "app")])).toEqual({
    kind: "missing",
  });
});
