import { expect, it } from "vite-plus/test";

import {
  planTerminalChrome,
  TERMINAL_MINIMUM_ROWS,
  terminalLineHeight,
  terminalRowHeight,
} from "./homeTerminalLayout";

/**
 * A phone-sized fixture in dp: a header with its spare band, the compact
 * header it may fall back to, the key row, and a 20 dp cell. Two rows need
 * 40 dp, so every rung boundary is exact and a one-dp change flips it.
 */
const phone = {
  headerFull: 100,
  headerCompact: 80,
  keyboard: 0,
  bottomInset: 0,
  accessory: 57,
  lineHeight: 20,
  minimumRows: TERMINAL_MINIMUM_ROWS,
} as const;

const planAt = (
  height: number,
  overrides: Partial<Parameters<typeof planTerminalChrome>[0]> = {},
) => planTerminalChrome({ ...phone, height, ...overrides });

it("keeps the ladder's rungs, in order, as the window shrinks", () => {
  const rungs: string[] = [];
  for (let height = 260; height >= 0; height -= 1) {
    const plan = planAt(height);
    const rung = `${plan.compactHeader ? "compact" : "full"}${plan.accessory ? "+keys" : ""}${
      plan.minimumRowsFit ? "" : " (floor missed)"
    }`;
    if (rungs.at(-1) !== rung) rungs.push(rung);
  }
  // The key row outlives the header's spare band, and the header's controls
  // outlive the key row: nothing is dropped before something cheaper is.
  expect(rungs).toEqual(["full+keys", "compact+keys", "full", "compact", "compact (floor missed)"]);
});

it("pins each rung at its height", () => {
  expect(planAt(400)).toEqual({ compactHeader: false, accessory: true, minimumRowsFit: true });
  expect(planAt(190)).toEqual({ compactHeader: true, accessory: true, minimumRowsFit: true });
  expect(planAt(150)).toEqual({ compactHeader: false, accessory: false, minimumRowsFit: true });
  expect(planAt(130)).toEqual({ compactHeader: true, accessory: false, minimumRowsFit: true });
});

it("admits the floor was missed instead of reserving chrome over no grid", () => {
  // One dp under the last rung: even compact chrome plus no key row cannot
  // hold two complete rows.
  expect(planAt(119)).toEqual({
    compactHeader: true,
    accessory: false,
    minimumRowsFit: false,
  });
  expect(planAt(0)).toEqual({ compactHeader: true, accessory: false, minimumRowsFit: false });
});

it("budgets the open keyboard in place of the bottom inset, never on top of it", () => {
  // A 1 dp keyboard and a 1 dp inset are the same budget; the 34 dp inset is
  // not charged while the keyboard is open.
  expect(planAt(197, { keyboard: 1, bottomInset: 34 })).toEqual(
    planAt(197, { keyboard: 0, bottomInset: 1 }),
  );
  expect(planAt(197, { keyboard: 1, bottomInset: 34 })).toEqual({
    compactHeader: true,
    accessory: true,
    minimumRowsFit: true,
  });
  // A huge home-indicator inset under an open keyboard is ignored entirely.
  expect(planAt(300, { keyboard: 100, bottomInset: 500 })).toEqual({
    compactHeader: false,
    accessory: true,
    minimumRowsFit: true,
  });
});

it("spends the native canvas inset before the key row", () => {
  const tight = { headerFull: 100, headerCompact: 95 };
  // Exactly two rows fit beside the full header and the key row...
  expect(planAt(197, tight)).toEqual({
    compactHeader: false,
    accessory: true,
    minimumRowsFit: true,
  });
  // ...but the 16 dp the Android canvas clips leaves 24 dp, so the key row
  // goes even though the header could shrink further.
  expect(planAt(197, { ...tight, nativeInset: 16 })).toEqual({
    compactHeader: false,
    accessory: false,
    minimumRowsFit: true,
  });
});

it("prefers the renderer's measured cell over the 1.35 em estimate", () => {
  expect(terminalLineHeight(10.5)).toBe(15);
  expect(terminalRowHeight(10.5)).toBe(15);
  // No report yet: null and a non-positive cell fall back to the estimate.
  expect(terminalRowHeight(10.5, null)).toBe(15);
  expect(terminalRowHeight(10.5, 0)).toBe(15);
  expect(terminalRowHeight(10.5, 22.5)).toBe(22.5);
  // Preference, not a maximum: a smaller measured cell wins too.
  expect(terminalRowHeight(10.5, 12)).toBe(12);
});

it("drops the key row when the measured cell is taller than the estimate", () => {
  // 10.5 sp at font scale 1.5 on a 2x display is a 22.5 dp cell, not 15 dp.
  const input = { ...phone, headerFull: 100, headerCompact: 95, height: 187 };
  expect(planTerminalChrome({ ...input, lineHeight: terminalLineHeight(10.5) })).toEqual({
    compactHeader: false,
    accessory: true,
    minimumRowsFit: true,
  });
  expect(planTerminalChrome({ ...input, lineHeight: terminalRowHeight(10.5, 22.5) })).toEqual({
    compactHeader: false,
    accessory: false,
    minimumRowsFit: true,
  });
});
