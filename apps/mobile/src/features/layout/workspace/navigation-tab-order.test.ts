/**
 * The tab bar gives Pulls and Issues one shared slot, and these helpers decide which one is left
 * out, how saved tab order and hidden lists fold into the bar, and where the selection lands when
 * its tab is gone. The order of the checks is the behavior, so every branch is pinned here.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  effectiveHiddenNavigationTabs,
  enabledNavigationTabs,
  NAVIGATION_TAB_ORDER,
  resolveNavigationTabOrder,
  resolveSelectedNavigationTab,
  sharedSlotAbsentee,
  visibleNavigationTabs,
  type NavigationTab,
} from "./navigation-tab-order";

describe("sharedSlotAbsentee", () => {
  // The holder flips first when it is hidden, and the absentee is then the other one, even when
  // it is hidden too: the hidden pullRequests gives pullRequests, the hidden issues gives issues.
  test.each([
    { selected: "pullRequests", last: undefined, hidden: [], expected: "issues" },
    { selected: "issues", last: undefined, hidden: [], expected: "pullRequests" },
    { selected: "threads", last: "issues", hidden: [], expected: "pullRequests" },
    { selected: "threads", last: "pullRequests", hidden: [], expected: "issues" },
    // Only last === "issues" holds the slot; any other value, "usage" included, falls back to pullRequests.
    { selected: "threads", last: "usage", hidden: [], expected: "issues" },
    {
      selected: "pullRequests",
      last: undefined,
      hidden: ["pullRequests"],
      expected: "pullRequests",
    },
    { selected: "issues", last: undefined, hidden: ["issues"], expected: "issues" },
  ] as const)(
    "selected $selected, last $last, hidden $hidden: $expected",
    ({ selected, last, hidden, expected }) => {
      expect(sharedSlotAbsentee(selected, last, hidden)).toBe(expected);
    },
  );
});

describe("effectiveHiddenNavigationTabs", () => {
  // With nothing selected from the shared slot, the holder falls back to pullRequests, so
  // the absentee, and the tab left out of the bar, is issues.
  test.each([
    { saved: undefined, selected: "threads", last: undefined, expected: ["issues"] },
    { saved: ["usage"], selected: "threads", last: undefined, expected: ["usage", "issues"] },
    { saved: ["usage"], selected: "issues", last: undefined, expected: ["usage", "pullRequests"] },
    {
      saved: ["usage"],
      selected: "pullRequests",
      last: undefined,
      expected: ["usage", "issues"],
    },
    {
      saved: ["usage", "usage", "bogus"],
      selected: "threads",
      last: undefined,
      expected: ["usage", "issues"],
    },
  ] as const)(
    "saved $saved, selected $selected, last $last: $expected",
    ({ saved, selected, last, expected }) => {
      expect(effectiveHiddenNavigationTabs(saved, selected, last)).toEqual(expected);
    },
  );
});

describe("resolveNavigationTabOrder", () => {
  test.each([
    { saved: undefined, expected: NAVIGATION_TAB_ORDER, sameReference: true },
    { saved: [], expected: NAVIGATION_TAB_ORDER, sameReference: true },
    {
      saved: ["usage", "threads"],
      expected: ["usage", "threads", "pullRequests", "issues"],
      sameReference: false,
    },
    {
      saved: ["workflows", "usage"],
      expected: ["usage", "threads", "pullRequests", "issues"],
      sameReference: false,
    },
    {
      saved: ["bogus", "threads", "threads"],
      expected: ["threads", "pullRequests", "issues", "usage"],
      sameReference: false,
    },
  ] as const)("saved $saved: $expected", ({ saved, expected, sameReference }) => {
    const order = resolveNavigationTabOrder(saved);
    expect(order).toEqual(expected);
    if (sameReference) expect(order).toBe(NAVIGATION_TAB_ORDER);
  });
});

describe("enabledNavigationTabs", () => {
  test.each([
    { saved: undefined, hidden: ["issues"], expected: ["threads", "pullRequests", "usage"] },
    {
      saved: ["usage", "threads"],
      hidden: ["threads"],
      expected: ["usage", "pullRequests", "issues"],
    },
  ] as const)("saved $saved, hidden $hidden: $expected", ({ saved, hidden, expected }) => {
    expect(enabledNavigationTabs(saved, hidden)).toEqual(expected);
  });
});

describe("visibleNavigationTabs", () => {
  test.each([
    { saved: undefined, hidden: undefined, capacity: 2, expected: ["threads", "pullRequests"] },
    { saved: undefined, hidden: undefined, capacity: 0, expected: [] },
    {
      saved: undefined,
      hidden: undefined,
      capacity: 4,
      expected: ["threads", "pullRequests", "issues", "usage"],
    },
  ] as const)(
    "saved $saved, hidden $hidden, capacity $capacity: $expected",
    ({ saved, hidden, capacity, expected }) => {
      expect(visibleNavigationTabs(saved, hidden, capacity)).toEqual(expected);
    },
  );
});

describe("resolveSelectedNavigationTab", () => {
  test.each([
    { saved: undefined, hidden: [], selected: "issues", expected: "issues" },
    { saved: undefined, hidden: ["issues"], selected: "issues", expected: "threads" },
    {
      saved: ["usage", "threads"],
      hidden: [],
      selected: "workflows",
      expected: "usage",
    },
    {
      saved: undefined,
      hidden: ["threads", "pullRequests", "issues", "usage"],
      selected: "issues",
      // Pins the current answer: with nothing enabled the function returns undefined, and its
      // caller guards against that rather than it having an explicit return type.
      expected: undefined,
    },
  ] as const)(
    "saved $saved, hidden $hidden, selected $selected: $expected",
    ({ saved, hidden, selected, expected }) => {
      expect(resolveSelectedNavigationTab(saved, hidden, selected as NavigationTab)).toBe(expected);
    },
  );
});
