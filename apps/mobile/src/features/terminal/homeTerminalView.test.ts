import { describe, expect, it, vi } from "vite-plus/test";

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
  requireNativeView: () => () => null,
}));

import { readTerminalStatus, type TerminalPhase, type TerminalStatus } from "./homeTerminalView";

const owner = (length: number) => "o".repeat(length);

const PHASES: ReadonlyArray<TerminalPhase> = [
  "connecting",
  "waiting",
  "opening",
  "ready",
  "ended",
  "unavailable",
  "closed",
  "failed",
];

const accepted: ReadonlyArray<{ label: string; value: unknown; expected: TerminalStatus }> = [
  {
    label: "the minimal ready status without undefined keys",
    value: { owner: "o1", phase: "ready" },
    expected: { owner: "o1", phase: "ready" },
  },
  ...PHASES.filter((phase) => phase !== "ready").map(
    (phase): { label: string; value: unknown; expected: TerminalStatus } => ({
      label: `the ${phase} phase`,
      value: { owner: "o1", phase },
      expected: { owner: "o1", phase },
    }),
  ),
  {
    label: "an owner at the 96-character bound",
    value: { owner: owner(96), phase: "ready" },
    expected: { owner: owner(96), phase: "ready" },
  },
  ...(["ctrl", "meta", "none"] as const).map(
    (modifier): { label: string; value: unknown; expected: TerminalStatus } => ({
      label: `the ${modifier} modifier`,
      value: { owner: "o1", phase: "ready", modifier },
      expected: { owner: "o1", phase: "ready", modifier },
    }),
  ),
  {
    label: "an active input with generation 3 on a ready phase",
    value: { owner: "o1", phase: "ready", input: { state: "active", generation: 3 } },
    expected: { owner: "o1", phase: "ready", input: { state: "active", generation: 3 } },
  },
  {
    label: "a suspended input with generation 1 on a ready phase",
    value: { owner: "o1", phase: "ready", input: { state: "suspended", generation: 1 } },
    expected: { owner: "o1", phase: "ready", input: { state: "suspended", generation: 1 } },
  },
  {
    label: "a 22.5 cell height",
    value: { owner: "o1", phase: "ready", cellHeight: 22.5 },
    expected: { owner: "o1", phase: "ready", cellHeight: 22.5 },
  },
  {
    label: "the maximum 200 cell height",
    value: { owner: "o1", phase: "ready", cellHeight: 200 },
    expected: { owner: "o1", phase: "ready", cellHeight: 200 },
  },
  {
    label: "a status with unknown extra fields, which are dropped",
    value: { owner: "o1", phase: "ready", unexpected: "drop me", nested: { x: 1 } },
    expected: { owner: "o1", phase: "ready" },
  },
];

const rejected: ReadonlyArray<{ label: string; value: unknown }> = [
  { label: "a non-object value", value: "ready" },
  { label: "null", value: null },
  { label: "an empty owner", value: { owner: "", phase: "ready" } },
  { label: "an owner past 96 characters", value: { owner: owner(97), phase: "ready" } },
  { label: "an unknown phase", value: { owner: "o1", phase: "paused" } },
  { label: "an unknown modifier", value: { owner: "o1", phase: "ready", modifier: "alt" } },
  {
    label: "input on a non-ready phase",
    value: { owner: "o1", phase: "opening", input: { state: "active", generation: 3 } },
  },
  {
    label: "a zero generation",
    value: { owner: "o1", phase: "ready", input: { state: "active", generation: 0 } },
  },
  {
    label: "a fractional generation",
    value: { owner: "o1", phase: "ready", input: { state: "active", generation: 1.5 } },
  },
  {
    label: "a NaN generation",
    value: { owner: "o1", phase: "ready", input: { state: "active", generation: Number.NaN } },
  },
  {
    label: "an unknown input state",
    value: { owner: "o1", phase: "ready", input: { state: "paused", generation: 3 } },
  },
  { label: "a zero cell height", value: { owner: "o1", phase: "ready", cellHeight: 0 } },
  { label: "a negative cell height", value: { owner: "o1", phase: "ready", cellHeight: -1 } },
  { label: "a cell height past 200", value: { owner: "o1", phase: "ready", cellHeight: 201 } },
  {
    label: "an infinite cell height",
    value: { owner: "o1", phase: "ready", cellHeight: Number.POSITIVE_INFINITY },
  },
];

describe("readTerminalStatus", () => {
  it.each(accepted)("accepts $label and returns exactly it", ({ value, expected }) => {
    expect(readTerminalStatus(value)).toStrictEqual(expected);
  });

  it.each(rejected)("rejects $label", ({ value }) => {
    expect(readTerminalStatus(value)).toBeNull();
  });

  it("returns no undefined modifier, input or cellHeight keys for a minimal status", () => {
    const status = readTerminalStatus({ owner: "o1", phase: "ready" });
    expect(status).toStrictEqual({ owner: "o1", phase: "ready" });
    expect(status && Object.keys(status)).toEqual(["owner", "phase"]);
  });
});
