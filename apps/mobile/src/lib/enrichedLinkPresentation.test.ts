/**
 * Table pins for the enriched skill and model reference helpers: which
 * `$skill` and `provider/model` mentions in a message become tappable links,
 * and which stay plain prose.
 */

import { describe, expect, it } from "vite-plus/test";

import type {
  SelectableMarkdownModel,
  SelectableMarkdownSkill,
} from "../native/SelectableMarkdownText.types";
import {
  enrichedModelDetails,
  enrichedModelLinkRegex,
  enrichedModelReference,
  enrichedSkillInstructionsPath,
  enrichedSkillLinkRegex,
  enrichedSkillReference,
  enrichedTextLinkRegex,
} from "./enrichedLinkPresentation";

const skill = { name: "review", path: "skills/review/SKILL.md" } as SelectableMarkdownSkill;
const model = {
  source: "openai/gpt-5",
  label: "GPT-5",
  providerLabel: "OpenAI",
  driver: "codex",
} as SelectableMarkdownModel;

const skillNamed = (name: string) => ({ name }) as SelectableMarkdownSkill;
const modelSourced = (source: string) => ({ source }) as SelectableMarkdownModel;

describe("enrichedSkillLinkRegex", () => {
  it.each([
    { name: "no skills", skills: undefined, input: "$review", expected: null },
    { name: "no skill names", skills: [], input: "$review", expected: null },
    {
      name: "an empty name is filtered",
      skills: [skillNamed("")],
      input: "$review",
      expected: null,
    },
    { name: "a bare mention", skills: [skillNamed("review")], input: "$review", expected: true },
    {
      name: "any currency symbol",
      skills: [skillNamed("review")],
      input: "€review",
      expected: true,
    },
    {
      name: "no word before it",
      skills: [skillNamed("review")],
      input: "x$review",
      expected: false,
    },
    {
      name: "no word after it",
      skills: [skillNamed("review")],
      input: "$review_x",
      expected: false,
    },
    {
      name: "no second currency symbol",
      skills: [skillNamed("review")],
      input: "$$review",
      expected: false,
    },
    { name: "case-sensitive", skills: [skillNamed("review")], input: "$REVIEW", expected: false },
    {
      name: "a dashed name",
      skills: [skillNamed("code-review")],
      input: "$code-review",
      expected: true,
    },
    { name: "an escaped dot", skills: [skillNamed("a.b")], input: "$a.b", expected: true },
    {
      name: "an escaped dot is literal",
      skills: [skillNamed("a.b")],
      input: "$axb",
      expected: false,
    },
  ])("$name", ({ skills, input, expected }) => {
    const regex = enrichedSkillLinkRegex(skills);
    if (expected === null) expect(regex).toBeNull();
    else expect(regex?.test(input)).toBe(expected);
  });
});

describe("enrichedSkillReference", () => {
  it.each([
    { name: "the fixture skill", url: "$review", skills: [skill], expected: skill },
    { name: "any currency symbol", url: "€review", skills: [skill], expected: skill },
    { name: "an unknown name", url: "$nope", skills: [skill], expected: undefined },
    { name: "no currency symbol", url: "review", skills: [skill], expected: undefined },
    { name: "a second currency run", url: "$review$more", skills: [skill], expected: undefined },
    { name: "no skills", url: "$review", skills: undefined, expected: undefined },
  ])("$name", ({ url, skills, expected }) => {
    expect(enrichedSkillReference(url, skills)).toBe(expected);
  });
});

describe("enrichedSkillInstructionsPath", () => {
  it.each([
    {
      name: "a workspace path",
      path: "skills/review/SKILL.md",
      expected: "skills/review/SKILL.md",
    },
    { name: "a scheme URL", path: "https://example.com/x", expected: undefined },
    { name: "an empty path", path: "", expected: undefined },
    { name: "no path", path: undefined, expected: undefined },
  ])("$name", ({ path, expected }) => {
    expect(enrichedSkillInstructionsPath({ path } as SelectableMarkdownSkill)).toBe(expected);
  });
});

describe("enrichedModelLinkRegex", () => {
  it.each([
    { name: "no models", models: undefined, input: "openai/gpt-5", expected: null },
    { name: "no model sources", models: [], input: "openai/gpt-5", expected: null },
    { name: "a bare mention", models: [model], input: "openai/gpt-5", expected: true },
    { name: "a sentence end", models: [model], input: "hi openai/gpt-5.", expected: true },
    { name: "no word before it", models: [model], input: "xopenai/gpt-5", expected: false },
    { name: "no word after it", models: [model], input: "openai/gpt-5x", expected: false },
    { name: "parentheses", models: [model], input: "(openai/gpt-5)", expected: true },
    { name: "a leading LRM", models: [model], input: "\u200Eopenai/gpt-5", expected: true },
    { name: "a trailing newline", models: [model], input: "openai/gpt-5\n", expected: true },
    { name: "an escaped plus", models: [modelSourced("a+b")], input: "a+b", expected: true },
    {
      name: "an escaped plus is literal",
      models: [modelSourced("a+b")],
      input: "aab",
      expected: false,
    },
  ])("$name", ({ models, input, expected }) => {
    const regex = enrichedModelLinkRegex(models);
    if (expected === null) expect(regex).toBeNull();
    else expect(regex?.test(input)).toBe(expected);
  });
});

describe("enrichedModelReference", () => {
  it.each([
    { name: "the fixture model", source: "openai/gpt-5", models: [model], expected: model },
    { name: "no models", source: "openai/gpt-5", models: undefined, expected: undefined },
    { name: "an unknown source", source: "nope", models: [model], expected: undefined },
  ])("$name", ({ source, models, expected }) => {
    expect(enrichedModelReference(source, models)).toBe(expected);
  });
});

describe("enrichedModelDetails", () => {
  it.each([
    {
      name: "provider label then source",
      model: { providerLabel: "OpenAI", source: "openai/gpt-5" } as SelectableMarkdownModel,
      expected: "OpenAI\nopenai/gpt-5",
    },
  ])("$name", ({ model, expected }) => {
    expect(enrichedModelDetails(model)).toBe(expected);
  });
});

describe("enrichedTextLinkRegex", () => {
  it.each([
    { name: "no skills or models", skills: undefined, models: undefined, expected: null },
    { name: "no names or models", skills: [], models: [], expected: null },
    {
      name: "skills only",
      skills: [skillNamed("review")],
      models: undefined,
      expected: ["$review"],
    },
    {
      name: "models only",
      skills: undefined,
      models: [model],
      expected: ["openai/gpt-5"],
    },
    {
      name: "both",
      skills: [skillNamed("review")],
      models: [model],
      expected: ["openai/gpt-5", "$review"],
    },
  ])("$name", ({ skills, models, expected }) => {
    const regex = enrichedTextLinkRegex(skills, models);
    if (expected === null) {
      expect(regex).toBeNull();
      return;
    }
    expect(regex).not.toBeNull();
    for (const input of expected) expect(regex?.test(input)).toBe(true);
  });
});
