/**
 * The composer draft operation registry: several operations share one draft,
 * a finish removes only its own controller, and an abort drops the set before
 * aborting so a late finish cannot delete a newer set.
 */

import { describe, expect, it, vi } from "vite-plus/test";

// The registry is module state, so every case re-imports a fresh module.
async function loadRegistry() {
  vi.resetModules();
  return import("./composerDraftOperations");
}

describe("composer draft operations", () => {
  it("reports no operations for a draft on a fresh module", async () => {
    const registry = await loadRegistry();

    expect(registry.hasComposerDraftOperations("d")).toBe(false);
  });

  it("marks a draft while an operation runs and clears it on finish", async () => {
    const registry = await loadRegistry();

    const operation = registry.startComposerDraftOperation("d");
    expect(registry.hasComposerDraftOperations("d")).toBe(true);
    expect(operation.signal.aborted).toBe(false);

    operation.finish();
    expect(registry.hasComposerDraftOperations("d")).toBe(false);
    expect(operation.signal.aborted).toBe(false);
  });

  it("keeps a draft marked until the last of several operations finishes", async () => {
    const registry = await loadRegistry();

    const first = registry.startComposerDraftOperation("d");
    const second = registry.startComposerDraftOperation("d");
    first.finish();
    expect(registry.hasComposerDraftOperations("d")).toBe(true);

    second.finish();
    expect(registry.hasComposerDraftOperations("d")).toBe(false);
  });

  it("aborts every operation on a draft and unmarks it", async () => {
    const registry = await loadRegistry();

    const first = registry.startComposerDraftOperation("d");
    const second = registry.startComposerDraftOperation("d");
    registry.abortComposerDraftOperations("d");

    expect(first.signal.aborted).toBe(true);
    expect(second.signal.aborted).toBe(true);
    expect(registry.hasComposerDraftOperations("d")).toBe(false);
  });

  it("ignores an abort for a draft with nothing running", async () => {
    const registry = await loadRegistry();

    expect(() => registry.abortComposerDraftOperations("d")).not.toThrow();
  });

  it("keeps a newer operation when an aborted one finishes late", async () => {
    const registry = await loadRegistry();

    const stale = registry.startComposerDraftOperation("d");
    registry.abortComposerDraftOperations("d");
    const current = registry.startComposerDraftOperation("d");

    stale.finish();
    expect(registry.hasComposerDraftOperations("d")).toBe(true);
    expect(current.signal.aborted).toBe(false);
  });

  it("tolerates a finish called twice", async () => {
    const registry = await loadRegistry();

    const operation = registry.startComposerDraftOperation("d");
    operation.finish();
    expect(() => operation.finish()).not.toThrow();
    expect(registry.hasComposerDraftOperations("d")).toBe(false);
  });

  it("aborts only the drafts a predicate matches", async () => {
    const registry = await loadRegistry();

    const a1 = registry.startComposerDraftOperation("a:1");
    const a2 = registry.startComposerDraftOperation("a:2");
    const b1 = registry.startComposerDraftOperation("b:1");
    registry.abortComposerDraftOperationsWhere((key) => key.startsWith("a:"));

    expect(a1.signal.aborted).toBe(true);
    expect(a2.signal.aborted).toBe(true);
    expect(b1.signal.aborted).toBe(false);
    expect(registry.hasComposerDraftOperations("a:1")).toBe(false);
    expect(registry.hasComposerDraftOperations("a:2")).toBe(false);
    expect(registry.hasComposerDraftOperations("b:1")).toBe(true);
  });

  it("aborts nothing when the predicate matches no draft", async () => {
    const registry = await loadRegistry();

    const operation = registry.startComposerDraftOperation("d");
    registry.abortComposerDraftOperationsWhere(() => false);

    expect(operation.signal.aborted).toBe(false);
    expect(registry.hasComposerDraftOperations("d")).toBe(true);
  });

  it("starts a fresh unaborted operation after an abort", async () => {
    const registry = await loadRegistry();

    registry.startComposerDraftOperation("d");
    registry.abortComposerDraftOperations("d");
    const next = registry.startComposerDraftOperation("d");

    expect(next.signal.aborted).toBe(false);
  });
});
