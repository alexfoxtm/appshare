/**
 * The table for `windowListState`: every offer phase, and the terminal facts a
 * caller adds. Order matters: a rejected request or a closed offer outranks a
 * stale offer still on screen. Plus one non-empty copy line per state.
 */

import { describe, expect, test } from "vite-plus/test";

import type { WindowChoice, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";
import {
  WINDOW_LIST_TIMEOUT_MS,
  windowListCopy,
  windowListRecovery,
  windowListState,
  type WindowListState,
} from "./mirrorOffers.ts";

const choice: WindowChoice = { id: "w1", app: "Safari", title: "Start Page", kind: "window" };

type Offer = { readonly phase: WindowOffer["phase"]; readonly choices: readonly WindowChoice[] };

describe("windowListState", () => {
  test.each<{
    name: string;
    offer: Offer | undefined;
    facts: { readonly failed?: boolean; readonly closed?: boolean };
    expected: WindowListState;
  }>([
    { name: "no offer yet is pending", offer: undefined, facts: {}, expected: "pending" },
    {
      name: "an available empty offer is pending",
      offer: { phase: "available", choices: [] },
      facts: {},
      expected: "pending",
    },
    {
      name: "a pending empty offer is pending",
      offer: { phase: "pending", choices: [] },
      facts: {},
      expected: "pending",
    },
    {
      name: "a denied offer is denied",
      offer: { phase: "denied", choices: [] },
      facts: {},
      expected: "denied",
    },
    {
      name: "a ready offer with no choices is empty",
      offer: { phase: "ready", choices: [] },
      facts: {},
      expected: "empty",
    },
    {
      name: "a ready offer with choices is choices",
      offer: { phase: "ready", choices: [choice] },
      facts: {},
      expected: "choices",
    },
    {
      name: "a failed request outranks a ready offer",
      offer: { phase: "ready", choices: [choice] },
      facts: { failed: true },
      expected: "failed",
    },
    {
      name: "a closed offer outranks a ready offer",
      offer: { phase: "ready", choices: [choice] },
      facts: { closed: true },
      expected: "closed",
    },
    {
      name: "no offer but a failed request is failed",
      offer: undefined,
      facts: { failed: true },
      expected: "failed",
    },
    {
      name: "no offer but a closed offer is closed",
      offer: undefined,
      facts: { closed: true },
      expected: "closed",
    },
    {
      name: "failed outranks closed",
      offer: undefined,
      facts: { failed: true, closed: true },
      expected: "failed",
    },
  ])("$name", ({ offer, facts, expected }) => {
    expect(windowListState(offer, facts)).toBe(expected);
  });
});

describe("windowListRecovery", () => {
  test("a pending list waits until the bounded timeout", () => {
    expect(windowListRecovery("pending", 0)).toBe("waiting");
    expect(windowListRecovery("pending", WINDOW_LIST_TIMEOUT_MS - 1)).toBe("waiting");
    expect(windowListRecovery("pending", WINDOW_LIST_TIMEOUT_MS)).toBe("retry");
  });

  test("an empty list owns its actions and a terminal state retries", () => {
    expect(windowListRecovery("empty", 0)).toBe("empty");
    expect(windowListRecovery("denied", 0)).toBe("retry");
    expect(windowListRecovery("failed", 0)).toBe("retry");
    expect(windowListRecovery("closed", 0)).toBe("retry");
    expect(windowListRecovery("choices", 0)).toBe("none");
  });
});

describe("windowListCopy", () => {
  const states: readonly WindowListState[] = [
    "pending",
    "denied",
    "empty",
    "choices",
    "failed",
    "closed",
  ];

  test("has a non-empty line for every state", () => {
    for (const state of states) {
      expect(windowListCopy[state]().trim()).not.toBe("");
    }
  });

  test("every line in the copy table is a non-empty string", () => {
    for (const key of Object.keys(windowListCopy) as (keyof typeof windowListCopy)[]) {
      expect(windowListCopy[key]().trim()).not.toBe("");
    }
  });
});
