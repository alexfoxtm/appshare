import { describe, expect, it } from "vite-plus/test";

import { isQueuedEditDraftKey, queuedEditDraftKey } from "./queued-edit-draft-key";

// Literal so the test fails if the marker is dropped from the key or the check.
const MARKER = "~queued-edit~";

describe("queuedEditDraftKey", () => {
  it.each([
    ["thread:env:project:t1", "run-1"],
    ["t", "r"],
    ["thread:with:colons", "run:with:colons"],
    ["", ""],
  ] as const)("builds %j + marker + %j", (threadKey, runId) => {
    const draftKey = queuedEditDraftKey(threadKey, runId);

    expect(draftKey).toBe(`${threadKey}${MARKER}${runId}`);
    expect(draftKey.split(MARKER)).toHaveLength(2);
  });

  it("gives different threads different keys", () => {
    expect(queuedEditDraftKey("thread-a", "run-1")).not.toBe(
      queuedEditDraftKey("thread-b", "run-1"),
    );
  });

  it("gives different runs different keys", () => {
    expect(queuedEditDraftKey("thread-a", "run-1")).not.toBe(
      queuedEditDraftKey("thread-a", "run-2"),
    );
  });

  it("never reuses one run's key for another run of the same thread", () => {
    const firstRun = queuedEditDraftKey("thread-a", "run-1");
    const secondRun = queuedEditDraftKey("thread-a", "run-2");

    expect(secondRun).not.toBe(firstRun);
    expect(isQueuedEditDraftKey(firstRun)).toBe(true);
    expect(isQueuedEditDraftKey(secondRun)).toBe(true);
  });
});

describe("isQueuedEditDraftKey", () => {
  it.each([
    [queuedEditDraftKey("thread-a", "run-1"), true],
    ["thread-a", false],
    ["", false],
  ] as const)("%j is %s", (draftKey, expected) => {
    expect(isQueuedEditDraftKey(draftKey)).toBe(expected);
  });
});
