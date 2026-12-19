// oxlint-disable-next-line t3code/no-dom-test-environment -- The hook renders through react-dom, which needs a DOM.
// @vitest-environment jsdom

import { RegistryContext } from "@effect/atom-react";
import type { AtomCommand, AtomCommandOptions } from "@t3tools/client-runtime/state/runtime";
import { AtomRegistry } from "effect/reactivity";
import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, test, vi } from "vite-plus/test";

const runtime = vi.hoisted(() => ({ runAtomCommand: vi.fn() }));

vi.mock("@t3tools/client-runtime/state/runtime", () => ({
  runAtomCommand: runtime.runAtomCommand,
}));

import { useAtomCommand } from "./use-atom-command.ts";

type Command = AtomCommand<string, string, never>;

const command = {
  label: "Send message",
  run: vi.fn(),
} as unknown as Command;

type CallOptions = Pick<AtomCommandOptions, "signal">;

function renderHook<T>(hook: () => T) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const registry = AtomRegistry.make();
  const result = { current: undefined as T };
  function Probe() {
    result.current = hook();
    return null;
  }
  return {
    registry,
    result,
    async mount() {
      await act(async () =>
        root.render(
          createElement(RegistryContext.Provider, { value: registry }, createElement(Probe)),
        ),
      );
    },
    async dispose() {
      await act(async () => root.unmount());
      registry.dispose();
      vi.unstubAllGlobals();
    },
  };
}

async function runHook(options?: string | Omit<AtomCommandOptions, "signal">, call?: CallOptions) {
  const rendered = renderHook(() => useAtomCommand(command, options));
  await rendered.mount();
  try {
    await act(async () => {
      await rendered.result.current("draft", call);
    });
  } finally {
    await rendered.dispose();
  }
  return { registry: rendered.registry, lastCall: runtime.runAtomCommand.mock.lastCall };
}

beforeEach(() => {
  runtime.runAtomCommand.mockReset();
  runtime.runAtomCommand.mockResolvedValue(undefined);
});

test("without options the command's own label is used and failures and defects are reported", async () => {
  const { registry, lastCall } = await runHook();

  expect(lastCall).toEqual([
    registry,
    command,
    "draft",
    { label: "Send message", reportFailure: true, reportDefect: true },
  ]);
});

test("a string option is the label and keeps both report flags on", async () => {
  const { lastCall } = await runHook("Retry send");

  expect(lastCall?.[3]).toEqual({
    label: "Retry send",
    reportFailure: true,
    reportDefect: true,
  });
});

test.each([
  {
    name: "given values win",
    options: { label: "Resend", reportFailure: false },
    expected: { label: "Resend", reportFailure: false, reportDefect: true },
  },
  {
    name: "missing values fall back",
    options: { reportDefect: false },
    expected: { label: "Send message", reportFailure: true, reportDefect: false },
  },
])("an object option: $name", async ({ options, expected }) => {
  const { lastCall } = await runHook(options);

  expect(lastCall?.[3]).toEqual(expected);
});

test("per-call options are spread last and override the hook's defaults", async () => {
  const signal = new AbortController().signal;
  const call = { label: "From the call", reportFailure: true, signal } as unknown as CallOptions;
  const { lastCall } = await runHook({ label: "From the hook", reportFailure: false }, call);

  expect(lastCall?.[3]).toEqual({
    label: "From the call",
    reportFailure: true,
    reportDefect: true,
    signal,
  });
});

test("runAtomCommand receives the registry from context, the command and the value", async () => {
  const { registry, lastCall } = await runHook();

  expect(lastCall?.[0]).toBe(registry);
  expect(lastCall?.[1]).toBe(command);
  expect(lastCall?.[2]).toBe("draft");
});
