/**
 * Pin `windowListState` precedence: the one mapping every Mirror surface uses
 * to name the window list. A rejected request (`failed`) or a dead offer
 * (`closed`) outranks a stale offer still on screen, and `failed` outranks
 * `closed` when both are set.
 */

import { describe, expect, test } from "vite-plus/test";

import type { WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";
import { windowListCopy, windowListState, type WindowListState } from "./mirrorOffers.ts";

const ONE_CHOICE: WindowChoice = {
  id: "10000000-0000-4000-8000-000000000001",
  app: "Safari",
  title: "Example",
  kind: "window",
};

const STATES: readonly WindowListState[] = [
  "pending",
  "denied",
  "empty",
  "choices",
  "failed",
  "closed",
];

type Row = {
  readonly name: string;
  readonly offer?: {
    readonly phase: "available" | "pending" | "ready" | "denied";
    readonly choices: readonly WindowChoice[];
  };
  readonly facts?: { readonly failed?: boolean; readonly closed?: boolean };
  readonly expected: WindowListState;
};

const ROWS: readonly Row[] = [
  { name: "no offer yet", offer: undefined, facts: {}, expected: "pending" },
  {
    name: "available offer with no choices",
    offer: { phase: "available", choices: [] },
    facts: {},
    expected: "pending",
  },
  {
    name: "pending offer with no choices",
    offer: { phase: "pending", choices: [] },
    facts: {},
    expected: "pending",
  },
  {
    name: "denied offer",
    offer: { phase: "denied", choices: [] },
    facts: {},
    expected: "denied",
  },
  {
    name: "ready offer with no choices",
    offer: { phase: "ready", choices: [] },
    facts: {},
    expected: "empty",
  },
  {
    name: "ready offer with one choice",
    offer: { phase: "ready", choices: [ONE_CHOICE] },
    facts: {},
    expected: "choices",
  },
  {
    name: "failed outranks a stale ready offer",
    offer: { phase: "ready", choices: [ONE_CHOICE] },
    facts: { failed: true },
    expected: "failed",
  },
  {
    name: "closed outranks a stale ready offer",
    offer: { phase: "ready", choices: [ONE_CHOICE] },
    facts: { closed: true },
    expected: "closed",
  },
  { name: "failed with no offer", offer: undefined, facts: { failed: true }, expected: "failed" },
  { name: "closed with no offer", offer: undefined, facts: { closed: true }, expected: "closed" },
  {
    name: "failed outranks closed",
    offer: undefined,
    facts: { failed: true, closed: true },
    expected: "failed",
  },
];

describe("windowListState", () => {
  test.each(ROWS)("$name", ({ offer, facts, expected }) => {
    expect(windowListState(offer, facts)).toBe(expected);
  });

  test("defaults facts to none and treats an empty facts object as no facts", () => {
    expect(windowListState(undefined)).toBe("pending");
    expect(windowListState({ phase: "ready", choices: [ONE_CHOICE] })).toBe("choices");
    expect(windowListState({ phase: "ready", choices: [ONE_CHOICE] }, {})).toBe("choices");
    expect(windowListState({ phase: "ready", choices: [ONE_CHOICE] }, { failed: false })).toBe(
      "choices",
    );
    expect(windowListState({ phase: "ready", choices: [ONE_CHOICE] }, { closed: false })).toBe(
      "choices",
    );
  });
});

describe("windowListCopy", () => {
  test("has a non-empty line for every state", () => {
    // Iterate the copy table itself, so a new key without a line or a new
    // WindowListState without copy is caught.
    for (const key of Object.keys(windowListCopy)) {
      const line = windowListCopy[key as keyof typeof windowListCopy]();
      expect(line, key).toBeTypeOf("string");
      expect(line.trim(), key).not.toBe("");
    }
    for (const state of STATES) {
      const line = windowListCopy[state]();
      expect(line, state).toBeTypeOf("string");
      expect(line.trim(), state).not.toBe("");
    }
    const missing = STATES.filter((state) => !(state in windowListCopy));
    expect(missing).toEqual([]);
  });
});
