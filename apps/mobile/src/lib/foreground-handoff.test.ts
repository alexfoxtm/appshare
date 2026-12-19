import { afterEach, expect, it } from "vite-plus/test";

import { beginForegroundHandoff, isForegroundHandoffActive } from "./foreground-handoff";

// The counter is module state, so every row drains the handoffs it began.
const begun: Array<() => void> = [];

afterEach(() => {
  for (const end of begun.splice(0)) end();
});

type Step = "begin" | { end: number };

const rows: Array<{ name: string; steps: Step[]; expected: boolean[] }> = [
  {
    name: "starts inactive",
    steps: [],
    expected: [false],
  },
  {
    name: "one handoff is active until its end",
    steps: ["begin", { end: 0 }],
    expected: [false, true, false],
  },
  {
    name: "ending one of two handoffs keeps the other active",
    steps: ["begin", "begin", { end: 0 }, { end: 1 }],
    expected: [false, true, true, true, false],
  },
  {
    name: "a double end drops the count once",
    steps: ["begin", "begin", { end: 0 }, { end: 0 }],
    expected: [false, true, true, true, true],
  },
  {
    name: "ending in reverse order gives the same result",
    steps: ["begin", "begin", { end: 1 }, { end: 0 }],
    expected: [false, true, true, true, false],
  },
  {
    name: "an end after everything ended does not make the count negative",
    steps: ["begin", { end: 0 }, { end: 0 }, "begin"],
    expected: [false, true, false, false, true],
  },
];

it.each(rows)("$name", ({ steps, expected }) => {
  expect(isForegroundHandoffActive()).toBe(expected[0]);
  steps.forEach((step, index) => {
    if (step === "begin") begun.push(beginForegroundHandoff());
    else begun[step.end]!();
    expect(isForegroundHandoffActive()).toBe(expected[index + 1]);
  });
});
