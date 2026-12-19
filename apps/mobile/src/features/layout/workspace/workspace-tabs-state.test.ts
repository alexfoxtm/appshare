/**
 * The workspace tab reducer owns per-tab search state, scroll restoration and
 * the native tab-slot mapping for every workspace page. A wrong branch silently
 * clears a search, restores the wrong scroll offset, or maps a native slot to
 * the wrong page, so each branch is pinned here.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  initialWorkspaceTabsState,
  NATIVE_WORKSPACE_TAB_SLOTS,
  shouldRestoreNativeSearch,
  workspaceTabForNativeSlot,
  workspaceTabsReducer,
  workspaceToolbarHeight,
  workspaceUsesColumns,
  type WorkspaceTab,
  type WorkspaceTabsAction,
  type WorkspaceTabsState,
} from "./workspace-tabs-state";

const run = (state: WorkspaceTabsState, ...actions: WorkspaceTabsAction[]) =>
  actions.reduce(workspaceTabsReducer, state);

describe("workspaceTabsReducer", () => {
  test("select bumps the revision, and reselecting the current tab is the same state", () => {
    const state = initialWorkspaceTabsState();
    const selected = run(state, { type: "select", tab: "issues" });
    expect(selected.selectedTab).toBe("issues");
    expect(selected.selectionRevision).toBe(state.selectionRevision + 1);
    expect(selected.tabs).toBe(state.tabs);
    expect(run(selected, { type: "select", tab: "issues" })).toBe(selected);
  });

  test("search records the entry offset from a resting tab, and keeps it once active", () => {
    const scrolled = run(initialWorkspaceTabsState(), {
      type: "scroll",
      tab: "threads",
      offset: 120,
    });

    const entered = run(scrolled, { type: "search" });
    expect(entered.tabs.threads).toMatchObject({
      searchMode: "active",
      scrollOffset: 120,
      searchEntryOffset: 120,
    });

    const moved = run(entered, { type: "scroll", tab: "threads", offset: 300 });
    const reentered = run(moved, { type: "search" });
    expect(reentered.tabs.threads.searchEntryOffset).toBe(120);
    expect(reentered.tabs.threads.scrollOffset).toBe(300);
  });

  test.each([
    {
      name: "query changes only its tab",
      seed: [] as WorkspaceTabsAction[],
      action: { type: "query", query: "abc", tab: "pullRequests" } as WorkspaceTabsAction,
      check: (before: WorkspaceTabsState, after: WorkspaceTabsState) => {
        expect(after.tabs.pullRequests.query).toBe("abc");
        expect(after.tabs.threads).toBe(before.tabs.threads);
        expect(after.tabs.issues).toBe(before.tabs.issues);
      },
    },
    {
      name: "expand is a no-op from resting",
      seed: [] as WorkspaceTabsAction[],
      action: { type: "expand" } as WorkspaceTabsAction,
      same: true,
    },
    {
      name: "expand moves an active search to expanded",
      seed: [{ type: "search" }] as WorkspaceTabsAction[],
      action: { type: "expand" } as WorkspaceTabsAction,
      check: (_before: WorkspaceTabsState, after: WorkspaceTabsState) => {
        expect(after.tabs.threads.searchMode).toBe("expanded");
      },
    },
    {
      name: "cancel clears the query, rests, and restores the entry offset",
      seed: [
        { type: "scroll", tab: "threads", offset: 90 },
        { type: "search" },
        { type: "query", query: "abc" },
        { type: "scroll", tab: "threads", offset: 400 },
      ] as WorkspaceTabsAction[],
      action: { type: "cancel" } as WorkspaceTabsAction,
      check: (_before: WorkspaceTabsState, after: WorkspaceTabsState) => {
        expect(after.tabs.threads).toEqual({
          query: "",
          searchMode: "resting",
          scrollOffset: 90,
          searchEntryOffset: 90,
        });
      },
    },
    {
      name: "cancel with scrollToTop zeroes the scroll and the entry offset",
      seed: [
        { type: "scroll", tab: "threads", offset: 90 },
        { type: "search" },
        { type: "query", query: "abc" },
      ] as WorkspaceTabsAction[],
      action: { type: "cancel", scrollToTop: true } as WorkspaceTabsAction,
      check: (_before: WorkspaceTabsState, after: WorkspaceTabsState) => {
        expect(after.tabs.threads).toMatchObject({
          query: "",
          searchMode: "resting",
          scrollOffset: 0,
          searchEntryOffset: 0,
        });
      },
    },
  ])("$name", ({ seed, action, check, same }) => {
    const before = run(initialWorkspaceTabsState(), ...seed);
    const after = workspaceTabsReducer(before, action);
    if (same) expect(after).toBe(before);
    check?.(before, after);
  });

  test("scroll changes only its tab, and the same offset is the same state", () => {
    const state = initialWorkspaceTabsState();
    const scrolled = run(state, { type: "scroll", tab: "issues", offset: 42 });
    expect(scrolled.tabs.issues.scrollOffset).toBe(42);
    expect(scrolled.tabs.threads).toBe(state.tabs.threads);
    expect(run(scrolled, { type: "scroll", tab: "issues", offset: 42 })).toBe(scrolled);
  });

  test.each(["usage", "workflows"] as const)("%s ignores the search actions", (tab) => {
    const state = initialWorkspaceTabsState();
    for (const action of [
      { type: "search" },
      { type: "query", query: "abc" },
      { type: "expand" },
      { type: "cancel" },
      { type: "cancel", scrollToTop: true },
    ] satisfies WorkspaceTabsAction[]) {
      expect(workspaceTabsReducer(state, { ...action, tab })).toBe(state);
    }
  });
});

describe("shouldRestoreNativeSearch", () => {
  test.each([
    { name: "resting", tab: { searchMode: "resting", query: "" }, keeps: false, expected: false },
    {
      name: "resting even where the caller keeps it open",
      tab: { searchMode: "resting", query: "" },
      keeps: true,
      expected: false,
    },
    { name: "active", tab: { searchMode: "active", query: "" }, keeps: false, expected: true },
    {
      name: "expanded with a query",
      tab: { searchMode: "expanded", query: "abc" },
      keeps: false,
      expected: true,
    },
    {
      name: "expanded empty",
      tab: { searchMode: "expanded", query: "" },
      keeps: false,
      expected: false,
    },
    {
      name: "expanded empty where the caller keeps it open",
      tab: { searchMode: "expanded", query: "" },
      keeps: true,
      expected: true,
    },
  ] as const)("$name: $expected", ({ tab, keeps, expected }) => {
    expect(
      shouldRestoreNativeSearch({ ...tab, scrollOffset: 0, searchEntryOffset: 0 }, keeps),
    ).toBe(expected);
  });
});

describe("native slots", () => {
  const order: readonly WorkspaceTab[] = ["threads", "pullRequests", "issues", "usage"];

  test("maps the slots in order, and settings always to settings", () => {
    expect(
      NATIVE_WORKSPACE_TAB_SLOTS.map((slot) => workspaceTabForNativeSlot(order, slot)),
    ).toEqual(["threads", "pullRequests", "issues", "usage", "settings"]);
    expect(workspaceTabForNativeSlot([], "settings")).toBe("settings");
  });

  test("returns null past the end of the order", () => {
    expect(workspaceTabForNativeSlot(order.slice(0, 2), "third")).toBeNull();
    expect(workspaceTabForNativeSlot(order, "fifth")).toBeNull();
  });
});

describe("workspaceUsesColumns", () => {
  test.each([
    { tab: "usage", settingsOpen: false, expected: false },
    { tab: "workflows", settingsOpen: false, expected: false },
    { tab: "threads", settingsOpen: false, expected: true },
    { tab: "pullRequests", settingsOpen: false, expected: true },
    { tab: "issues", settingsOpen: false, expected: true },
    { tab: "usage", settingsOpen: true, expected: true },
  ] as const)("$tab, settings $settingsOpen: $expected", ({ tab, settingsOpen, expected }) => {
    expect(workspaceUsesColumns(tab, settingsOpen)).toBe(expected);
  });
});

describe("workspaceToolbarHeight", () => {
  test("is one row unless expanded, where it is two rows plus the gap", () => {
    expect(workspaceToolbarHeight("resting")).toBe(48);
    expect(workspaceToolbarHeight("active")).toBe(48);
    expect(workspaceToolbarHeight("expanded")).toBe(48 * 2 + 10);
  });
});
