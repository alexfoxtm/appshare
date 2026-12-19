import { describe, expect, it } from "vite-plus/test";

import {
  applyCtrlModifier,
  applyTerminalModifier,
  stripKeySequence,
  takeTerminalModifier,
  takeTerminalSendModifier,
  terminalGridSizeForArea,
  toggleTerminalModifier,
  type TerminalCursorKeysMode,
  type TerminalModifier,
  type TerminalStripKey,
} from "./terminalKeySequences";

const ESC = "\u001b";

describe("stripKeySequence", () => {
  // Every fixed strip key, exactly, in both DECCKM modes.
  const table: ReadonlyArray<readonly [TerminalStripKey, string, string]> = [
    ["up", `${ESC}[A`, `${ESC}OA`],
    ["down", `${ESC}[B`, `${ESC}OB`],
    ["left", `${ESC}[D`, `${ESC}OD`],
    ["right", `${ESC}[C`, `${ESC}OC`],
    ["esc", ESC, ESC],
    ["tab", "\t", "\t"],
    ["tilde", "~", "~"],
    ["pipe", "|", "|"],
    ["slash", "/", "/"],
    ["dash", "-", "-"],
  ];

  it.each(table)("%s is %j normally and %j in application mode", (key, normal, application) => {
    expect(stripKeySequence(key, "normal")).toBe(normal);
    expect(stripKeySequence(key, "application")).toBe(application);
  });

  it("defaults to the normal mode", () => {
    expect(stripKeySequence("up")).toBe(`${ESC}[A`);
  });
});

describe("applyTerminalModifier", () => {
  it.each(["normal", "application"] as const)(
    "encodes modified arrows as CSI 1;<mod> in %s mode",
    (mode: TerminalCursorKeysMode) => {
      const up = stripKeySequence("up", mode);
      expect(applyTerminalModifier({ data: up, modifier: "ctrl" })).toEqual({
        kind: "write",
        data: `${ESC}[1;5A`,
      });
      expect(applyTerminalModifier({ data: up, modifier: "meta" })).toEqual({
        kind: "write",
        data: `${ESC}[1;3A`,
      });
    },
  );

  it("keeps the arrow's final byte for every arrow", () => {
    for (const key of ["up", "down", "left", "right"] as const) {
      const application = stripKeySequence(key, "application");
      const final = application.at(-1);
      expect(applyTerminalModifier({ data: application, modifier: "ctrl" })).toEqual({
        kind: "write",
        data: `${ESC}[1;5${final}`,
      });
    }
  });

  it("maps Ctrl to the C0 byte and Meta to one ESC prefix", () => {
    expect(applyTerminalModifier({ data: "a", modifier: "ctrl" })).toEqual({
      kind: "write",
      data: "\u0001",
    });
    expect(applyTerminalModifier({ data: "a", modifier: "meta" })).toEqual({
      kind: "write",
      data: `${ESC}a`,
    });
    expect(applyTerminalModifier({ data: ESC, modifier: "meta" })).toEqual({
      kind: "write",
      data: `${ESC}${ESC}`,
    });
  });

  it("is the host paste chord on a Mac and a forwarded Ctrl+V elsewhere", () => {
    expect(applyTerminalModifier({ data: "v", modifier: "meta", hostPlatform: "mac" })).toEqual({
      kind: "paste",
    });
    expect(applyTerminalModifier({ data: "v", modifier: "ctrl", hostPlatform: "mac" })).toEqual({
      kind: "write",
      data: "\u0016",
    });
    expect(applyTerminalModifier({ data: "v", modifier: "ctrl", hostPlatform: "linux" })).toEqual({
      kind: "paste",
    });
  });

  it("never turns a modified arrow into a meta prefix", () => {
    const down = applyTerminalModifier({ data: `${ESC}[B`, modifier: "meta" });
    expect(down).toEqual({ kind: "write", data: `${ESC}[1;3B` });
  });
});

describe("applyCtrlModifier", () => {
  const table: ReadonlyArray<readonly [string, string]> = [
    ["a", "\u0001"],
    ["z", "\u001a"],
    ["@", "\u0000"],
    [" ", "\u0000"],
    ["[", ESC],
    ["\\", "\u001c"],
    ["]", "\u001d"],
    ["^", "\u001e"],
    ["_", "\u001f"],
    ["?", "\u007f"],
    ["1", "1"],
  ];

  it.each(table)("maps %j to %j", (input, expected) => {
    expect(applyCtrlModifier(input)).toBe(expected);
  });
});

describe("one-shot modifier latch", () => {
  it("arms, replaces and releases", () => {
    expect(toggleTerminalModifier(null, "ctrl")).toBe("ctrl");
    expect(toggleTerminalModifier("ctrl", "ctrl")).toBeNull();
    expect(toggleTerminalModifier("ctrl", "meta")).toBe("meta");
    expect(toggleTerminalModifier("meta", "ctrl")).toBe("ctrl");
  });

  it("is read once and cleared for the next key", () => {
    expect(takeTerminalModifier("meta")).toEqual({ modifier: "meta", next: null });
    expect(takeTerminalModifier(null)).toEqual({ modifier: null, next: null });
  });
});

describe("a hold keeps its modifier", () => {
  it("applies the held modifier to every repeat and clears the latch once", () => {
    // The route's latch is state: it starts armed and is spent by the first
    // send. Every repeat of the hold still carries the modifier it started
    // with, so later repeats must not fall back to a plain key.
    let pending: TerminalModifier | null = "ctrl";
    const applied: Array<TerminalModifier | null> = [];
    for (let repeat = 0; repeat < 4; repeat++) {
      const { modifier, next } = takeTerminalSendModifier({ pending, hold: "ctrl" });
      applied.push(modifier);
      pending = next;
    }
    expect(applied).toEqual(["ctrl", "ctrl", "ctrl", "ctrl"]);
    // The latch was spent exactly once: the next ordinary key is plain.
    expect(pending).toBeNull();
    expect(takeTerminalSendModifier({ pending }).modifier).toBeNull();
  });

  it("never lets a hold arm a latch it did not have", () => {
    expect(takeTerminalSendModifier({ pending: null, hold: null })).toEqual({
      modifier: null,
      next: null,
    });
    expect(takeTerminalSendModifier({ pending: "meta" })).toEqual({
      modifier: "meta",
      next: null,
    });
  });
});

describe("terminalGridSizeForArea", () => {
  it.each([
    // 10 pt: a 6.2 x 13.5 cell.
    [
      { width: 624, height: 270, fontSize: 10 },
      { cols: 100, rows: 20 },
    ],
    // Floors, not rounds.
    [
      { width: 629, height: 279, fontSize: 10 },
      { cols: 101, rows: 20 },
    ],
    // The wire's floor keeps a sliver usable.
    [
      { width: 10, height: 10, fontSize: 10 },
      { cols: 20, rows: 5 },
    ],
    // The wire's ceiling bounds the grid.
    [
      { width: 100_000, height: 100_000, fontSize: 6 },
      { cols: 400, rows: 200 },
    ],
  ])("%j fits %j", (area, expected) => {
    expect(terminalGridSizeForArea(area)).toEqual(expected);
  });

  it("grows when the keyboard closes and shrinks when it opens", () => {
    const open = terminalGridSizeForArea({ width: 390, height: 300, fontSize: 10 });
    const closed = terminalGridSizeForArea({ width: 390, height: 700, fontSize: 10 });
    expect(closed.cols).toBe(open.cols);
    expect(closed.rows).toBeGreaterThan(open.rows);
  });
});
