import { readdirSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";

import { expect, it } from "vite-plus/test";

// Babel ships no types for this dependency, so load it through Node's own resolver.
const { parseSync } = createRequire(import.meta.url)("@babel/core") as {
  parseSync: (
    code: string,
    options: {
      readonly filename: string;
      readonly babelrc: boolean;
      readonly configFile: boolean;
      readonly parserOpts: { readonly sourceType: "module"; readonly plugins: string[] };
    },
  ) => unknown;
};

/**
 * Every control the Settings tree renders directly, including the wrappers
 * whose accessible name comes from their `label` or `title` prop.
 */
const INTERACTIVE_TAGS = new Set([
  "Button",
  "DuoEdgeRailButton",
  "FontSizeSliderRow",
  "ListChoiceRow",
  "ListRow",
  "ListToggleRow",
  "Menu",
  "Pressable",
  "RowPressable",
  "SettingsRow",
  "SettingsSwitchRow",
  "Slider",
  "SliderRow",
  "Switch",
  "TextInput",
  "ThemedSwitch",
]);

/** Props a control or its component uses as the accessible name. */
const NAME_ATTRIBUTES = new Set(["accessibilityLabel", "label", "title"]);

interface AstNode {
  readonly type?: string;
  readonly [key: string]: unknown;
}

const isNode = (value: unknown): value is AstNode =>
  typeof value === "object" && value !== null && typeof (value as AstNode).type === "string";

const settingsDirectory = fileURLToPath(new URL(".", import.meta.url));

function sourceFiles(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) return sourceFiles(path);
    return /\.tsx$/.test(entry.name) && !/\.test\.tsx$/.test(entry.name) ? [path] : [];
  });
}

function attributeName(attribute: AstNode): string | undefined {
  if (attribute.type !== "JSXAttribute" || !isNode(attribute.name)) return undefined;
  return typeof attribute.name.name === "string" ? attribute.name.name : undefined;
}

function lineOf(node: AstNode): number | undefined {
  const loc = node.loc;
  if (typeof loc !== "object" || loc === null || !("start" in loc)) return undefined;
  const start = (loc as { start?: unknown }).start;
  if (typeof start !== "object" || start === null || !("line" in start)) return undefined;
  const line = (start as { line?: unknown }).line;
  return typeof line === "number" ? line : undefined;
}

function unlabeledControls(file: string): string[] {
  const source = readFileSync(file, "utf8");
  const ast = parseSync(source, {
    filename: file,
    babelrc: false,
    configFile: false,
    parserOpts: { sourceType: "module", plugins: ["jsx", "typescript"] },
  }) as unknown as AstNode | null;
  const found: string[] = [];

  const visit = (node: AstNode): void => {
    if (node.type === "JSXOpeningElement") {
      const tag =
        isNode(node.name) &&
        node.name.type === "JSXIdentifier" &&
        typeof node.name.name === "string"
          ? node.name.name
          : undefined;
      const attributes = Array.isArray(node.attributes) ? node.attributes.filter(isNode) : [];
      if (tag !== undefined && INTERACTIVE_TAGS.has(tag)) {
        // A spread forwards the caller's props, which carry the name at the call site.
        const spread = attributes.some((attribute) => attribute.type === "JSXSpreadAttribute");
        const named = attributes.some((attribute) => {
          const name = attributeName(attribute);
          return name !== undefined && NAME_ATTRIBUTES.has(name);
        });
        if (!spread && !named) {
          found.push(`${relative(settingsDirectory, file)}:${lineOf(node) ?? "?"} <${tag}>`);
        }
      }
    }
    for (const [key, value] of Object.entries(node)) {
      if (key === "loc") continue;
      if (Array.isArray(value)) value.filter(isNode).forEach(visit);
      else if (isNode(value)) visit(value);
    }
  };

  if (ast) visit(ast);
  return found;
}

it("gives every interactive Settings control an accessible name", () => {
  const files = sourceFiles(settingsDirectory);
  expect(files.length).toBeGreaterThan(0);
  expect(files.flatMap(unlabeledControls)).toEqual([]);
});
