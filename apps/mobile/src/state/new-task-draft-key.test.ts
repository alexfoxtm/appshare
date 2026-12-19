import { describe, expect, it } from "vite-plus/test";

import {
  isNewTaskDraftKey,
  newTaskDraftKey,
  parseLegacyNewTaskDraftKey,
  restoredNewTaskDraftKey,
} from "./new-task-draft-key";

describe("building new-task draft keys", () => {
  it("prefixes a draft id", () => {
    expect(newTaskDraftKey("d1")).toBe("new-task:d1");
  });

  it("marks a restored draft with its message id", () => {
    expect(restoredNewTaskDraftKey("m1")).toBe("new-task:restored-m1");
  });

  it("recognizes both forms it builds", () => {
    expect(isNewTaskDraftKey(newTaskDraftKey("d1"))).toBe(true);
    expect(isNewTaskDraftKey(restoredNewTaskDraftKey("m1"))).toBe(true);
  });
});

describe("isNewTaskDraftKey", () => {
  it.each([
    ["new-task:d1", true],
    // The prefix alone is still a new-task key; parsing rejects it later.
    ["new-task:", true],
    ["new-task", false],
    ["thread:new-task:x", false],
    ["", false],
  ] as const)("%j is %s", (draftKey, expected) => {
    expect(isNewTaskDraftKey(draftKey)).toBe(expected);
  });
});

describe("parseLegacyNewTaskDraftKey", () => {
  it.each([
    ["new-task:env1:proj1", { environmentId: "env1", projectId: "proj1" }],
    // The last colon splits, so ids that contain colons round-trip.
    ["new-task:env1:proj1:child", { environmentId: "env1:proj1", projectId: "child" }],
    ["new-task:env:with:colon:proj", { environmentId: "env:with:colon", projectId: "proj" }],
    // A key missing either half is rejected instead of landing in the wrong project.
    ["new-task::proj1", null],
    ["new-task:env1:", null],
    ["new-task:env1", null],
    ["new-task:", null],
    ["thread:env1:proj1", null],
    ["", null],
  ] as const)("%j parses to %j", (draftKey, expected) => {
    const parsed = parseLegacyNewTaskDraftKey(draftKey);
    if (expected === null) {
      expect(parsed).toBeNull();
    } else {
      expect(parsed).toEqual(expected);
    }
  });
});
