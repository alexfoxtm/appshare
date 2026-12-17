import { expect, test } from "vite-plus/test";

import { m } from "../../i18n/messages";
import {
  WORKSPACE_REGION_LABELS,
  WORKSPACE_REGION_ORDER,
  workspaceRegionLabel,
} from "./workspace-regions";

test("every phone layout region has a spoken name", () => {
  for (const region of WORKSPACE_REGION_ORDER) {
    expect(workspaceRegionLabel(region).trim()).not.toBe("");
  }
});

test("a region's name is its message, resolved", () => {
  for (const region of WORKSPACE_REGION_ORDER) {
    expect(workspaceRegionLabel(region)).toBe(m(WORKSPACE_REGION_LABELS[region]));
  }
});

test("region names are distinct, so a reader can tell the regions apart", () => {
  const labels = WORKSPACE_REGION_ORDER.map((region) => workspaceRegionLabel(region));
  expect(new Set(labels).size).toBe(labels.length);
});

test("the label map covers exactly the regions, in their reading order", () => {
  expect(Object.keys(WORKSPACE_REGION_LABELS).sort()).toEqual([...WORKSPACE_REGION_ORDER].sort());
});
