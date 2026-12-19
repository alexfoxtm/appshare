import { describe, expect, it } from "vite-plus/test";
import {
  ProviderInstanceId,
  type ModelCapabilities,
  type ProviderOptionDescriptor,
  type ProviderOptionSelection,
} from "@t3tools/contracts";
import {
  buildProviderOptionSelectionsFromDescriptors,
  createModelCapabilities,
  createModelSelection,
} from "@t3tools/shared/model";

import {
  applyProviderOptionSelection,
  resolveProviderOptionDescriptors,
  withImplicitFastModeSelection,
} from "./providerOptions";

const effortDescriptor: ProviderOptionDescriptor = {
  id: "reasoningEffort",
  label: "Reasoning",
  type: "select",
  options: [
    { id: "low", label: "Low" },
    { id: "high", label: "High", isDefault: true },
  ],
  currentValue: "high",
};

const fastModeDescriptor: ProviderOptionDescriptor = {
  id: "fastMode",
  label: "Fast",
  type: "boolean",
  currentValue: false,
};

const descriptors: ReadonlyArray<ProviderOptionDescriptor> = [effortDescriptor, fastModeDescriptor];

const fastCapabilities: ModelCapabilities = createModelCapabilities({
  optionDescriptors: [{ id: "fastMode", label: "Fast", type: "boolean", currentValue: true }],
});

const instanceId = ProviderInstanceId.make("claudeAgent");
const providers = [
  {
    instanceId,
    models: [{ slug: "claude-fast", capabilities: fastCapabilities }],
  },
];

describe("applyProviderOptionSelection", () => {
  it.each<{
    name: string;
    descriptors: ReadonlyArray<ProviderOptionDescriptor>;
    change: ProviderOptionSelection;
    expected: ReadonlyArray<ProviderOptionSelection> | null;
  }>([
    {
      name: "rejects an unknown option id",
      descriptors,
      change: { id: "missing", value: true },
      expected: null,
    },
    {
      name: "rejects a non-boolean value for a boolean option",
      descriptors,
      change: { id: "fastMode", value: "yes" },
      expected: null,
    },
    {
      name: "applies a boolean value and keeps the other options",
      descriptors,
      change: { id: "fastMode", value: true },
      expected: [
        { id: "reasoningEffort", value: "high" },
        { id: "fastMode", value: true },
      ],
    },
    {
      name: "rejects an unlisted choice for a select option",
      descriptors,
      change: { id: "reasoningEffort", value: "medium" },
      expected: null,
    },
    {
      name: "rejects a non-string value for a select option",
      descriptors,
      change: { id: "reasoningEffort", value: true },
      expected: null,
    },
    {
      name: "applies a listed select choice and keeps the other options",
      descriptors,
      change: { id: "reasoningEffort", value: "low" },
      expected: [
        { id: "reasoningEffort", value: "low" },
        { id: "fastMode", value: false },
      ],
    },
    {
      name: "returns null for an empty descriptor list",
      descriptors: [],
      change: { id: "fastMode", value: true },
      expected: null,
    },
  ])("$name", ({ descriptors, change, expected }) => {
    expect(applyProviderOptionSelection(descriptors, change)).toEqual(expected);
  });

  it("changing a select back to its default yields the full default list", () => {
    const defaults = buildProviderOptionSelectionsFromDescriptors(descriptors);
    const changed = applyProviderOptionSelection(descriptors, {
      id: "reasoningEffort",
      value: "low",
    });

    expect(changed).not.toEqual(defaults);
    expect(
      applyProviderOptionSelection(descriptors, { id: "reasoningEffort", value: "high" }),
    ).toEqual(defaults);
  });
});

describe("withImplicitFastModeSelection", () => {
  it("returns the same selection for an unknown provider", () => {
    const selection = createModelSelection(ProviderInstanceId.make("codex"), "gpt-5", [
      { id: "fastMode", value: true },
    ]);

    expect(withImplicitFastModeSelection(selection, providers)).toBe(selection);
  });

  it("spells out the implicit Fast option for a fast-capable model", () => {
    const selection = createModelSelection(instanceId, "claude-fast");

    expect(withImplicitFastModeSelection(selection, providers)).toEqual({
      instanceId,
      model: "claude-fast",
      options: [{ id: "fastMode", value: false }],
    });
  });

  it("returns the same selection when Fast is already explicit", () => {
    const selection = createModelSelection(instanceId, "claude-fast", [
      { id: "fastMode", value: true },
    ]);

    expect(withImplicitFastModeSelection(selection, providers)).toBe(selection);
  });
});

describe("resolveProviderOptionDescriptors", () => {
  it.each<{
    name: string;
    capabilities: ModelCapabilities | null | undefined;
    selections: ReadonlyArray<ProviderOptionSelection> | null | undefined;
    expected: ReadonlyArray<ProviderOptionDescriptor>;
  }>([
    {
      name: "returns no descriptors without capabilities",
      capabilities: undefined,
      selections: [{ id: "fastMode", value: true }],
      expected: [],
    },
    {
      name: "returns no descriptors for null capabilities",
      capabilities: null,
      selections: null,
      expected: [],
    },
    {
      name: "fills the implicit Fast default when selections are null",
      capabilities: fastCapabilities,
      selections: null,
      expected: [{ id: "fastMode", label: "Fast", type: "boolean", currentValue: false }],
    },
  ])("$name", ({ capabilities, selections, expected }) => {
    expect(resolveProviderOptionDescriptors({ capabilities, selections })).toEqual(expected);
  });
});
