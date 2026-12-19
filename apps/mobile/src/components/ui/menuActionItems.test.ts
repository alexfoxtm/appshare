import type { MenuAction } from "@react-native-menu/menu";
import { describe, expect, it } from "vite-plus/test";

import type { AppBarMenuItem } from "./AppBar.types";
import {
  appBarMenuItemsFromActions,
  findAppBarMenuItem,
  menuActionsFromAppBarItems,
} from "./menuActionItems";

const anyOnPress = expect.any(Function);

function leafItem(item: AppBarMenuItem | undefined) {
  if (!item || "items" in item) throw new Error("expected an action item");
  return item;
}

function groupItem(item: AppBarMenuItem | undefined) {
  if (!item || !("items" in item)) throw new Error("expected a group item");
  return item;
}

describe("appBarMenuItemsFromActions", () => {
  const onSelect = () => {};

  const cases: ReadonlyArray<readonly [name: string, actions: MenuAction[], expected: unknown]> = [
    [
      "maps a leaf's fields, turning state on into selected",
      [
        {
          id: "copy",
          title: "Copy",
          subtitle: "Text",
          image: "doc",
          imageColor: "#f00",
          state: "on",
          attributes: { disabled: true },
        },
      ],
      [
        {
          id: "copy",
          title: "Copy",
          subtitle: "Text",
          icon: "doc",
          iconColor: "#f00",
          selected: true,
          disabled: true,
          onPress: anyOnPress,
        },
      ],
    ],
    [
      "invents an id from the index when a leaf has none",
      [{ id: "first", title: "First" }, { title: "Second" }],
      [
        { id: "first", title: "First", selected: false, onPress: anyOnPress },
        { id: "1", title: "Second", selected: false, onPress: anyOnPress },
      ],
    ],
    [
      "maps state off and a missing state to selected false",
      [
        { id: "off", title: "Off", state: "off" },
        { id: "none", title: "None" },
      ],
      [
        { id: "off", title: "Off", selected: false, onPress: anyOnPress },
        { id: "none", title: "None", selected: false, onPress: anyOnPress },
      ],
    ],
    [
      "leaves disabled undefined for a leaf without attributes",
      [{ id: "plain", title: "Plain" }],
      [
        {
          id: "plain",
          title: "Plain",
          selected: false,
          disabled: undefined,
          onPress: anyOnPress,
        },
      ],
    ],
    [
      "drops attributes.destructive (current behavior, pinned on purpose)",
      [{ id: "delete", title: "Delete", attributes: { destructive: true } }],
      [{ id: "delete", title: "Delete", selected: false, onPress: anyOnPress }],
    ],
    [
      "maps a group without onPress",
      [
        {
          id: "g",
          title: "More",
          image: "ellipsis",
          subactions: [{ id: "nested", title: "Nested" }],
        },
      ],
      [
        {
          id: "g",
          title: "More",
          icon: "ellipsis",
          items: [{ id: "nested", title: "Nested", selected: false, onPress: anyOnPress }],
        },
      ],
    ],
    [
      "maps a group with empty subactions as a leaf",
      [{ id: "g", title: "More", subactions: [] }],
      [{ id: "g", title: "More", selected: false, onPress: anyOnPress }],
    ],
  ];

  it.each(cases)("%s", (_name, actions, expected) => {
    expect(appBarMenuItemsFromActions(actions, onSelect)).toEqual(expected);
  });

  it("passes a nested leaf's id to onSelect", () => {
    const selected: string[] = [];
    const [group] = appBarMenuItemsFromActions(
      [{ id: "g", title: "More", subactions: [{ id: "nested", title: "Nested" }] }],
      (id) => selected.push(id),
    );
    leafItem(groupItem(group).items[0]).onPress();
    expect(selected).toEqual(["nested"]);
  });
});

describe("menuActionsFromAppBarItems", () => {
  const onPress = () => {};

  const cases: ReadonlyArray<readonly [name: string, items: AppBarMenuItem[], expected: unknown]> =
    [
      [
        "maps a leaf's fields and rebuilds its attributes",
        [
          {
            id: "copy",
            title: "Copy",
            subtitle: "Text",
            icon: "doc",
            iconColor: "#f00",
            selected: true,
            disabled: true,
            destructive: true,
            onPress,
          },
        ],
        [
          {
            id: "copy",
            title: "Copy",
            subtitle: "Text",
            image: "doc",
            imageColor: "#f00",
            state: "on",
            attributes: { disabled: true, destructive: true },
          },
        ],
      ],
      [
        "maps selected false to no state",
        [{ id: "a", title: "A", selected: false, onPress }],
        [{ id: "a", title: "A", state: undefined }],
      ],
      [
        "leaves attributes undefined when disabled and destructive are false",
        [{ id: "a", title: "A", disabled: false, destructive: false, onPress }],
        [{ id: "a", title: "A", attributes: undefined }],
      ],
      [
        "keeps a titled inline group as one action",
        [
          {
            id: "g",
            title: "Group",
            icon: "ellipsis",
            inline: true,
            items: [{ id: "a", title: "A", onPress }],
          },
        ],
        [
          {
            id: "g",
            title: "Group",
            image: "ellipsis",
            displayInline: true,
            subactions: [{ id: "a", title: "A" }],
          },
        ],
      ],
      [
        "flattens an untitled inline group into its children",
        [
          {
            id: "g",
            inline: true,
            items: [
              { id: "a", title: "A", onPress },
              { id: "b", title: "B", onPress },
            ],
          },
        ],
        [
          { id: "a", title: "A" },
          { id: "b", title: "B" },
        ],
      ],
      [
        "keeps an untitled group as one action with an empty title",
        [{ id: "g", items: [{ id: "a", title: "A", onPress }] }],
        [{ id: "g", title: "", subactions: [{ id: "a", title: "A" }] }],
      ],
    ];

  it.each(cases)("%s", (_name, items, expected) => {
    expect(menuActionsFromAppBarItems(items)).toEqual(expected);
  });
});

describe("round trip", () => {
  it("keeps every leaf's fields from Menu actions to the AppBar and back", () => {
    const actions: MenuAction[] = [
      {
        id: "group",
        title: "Group",
        subactions: [
          {
            id: "copy",
            title: "Copy",
            subtitle: "Text",
            image: "doc",
            imageColor: "#f00",
            state: "on",
            attributes: { disabled: true, destructive: true },
          },
          { title: "No id", image: "plus" },
        ],
      },
      {
        id: "inline",
        title: "",
        displayInline: true,
        subactions: [{ id: "inline-leaf", title: "Inline leaf", state: "on" }],
      },
      { id: "plain", title: "Plain" },
    ];

    // `destructive` never survives the AppBar side: appBarMenuItemsFromActions drops it.
    // `state` survives only as "on"; "off" and "mixed" come back as undefined.
    // An inline group does not stay inline: the AppBar side has no inline flag.
    expect(menuActionsFromAppBarItems(appBarMenuItemsFromActions(actions, () => {}))).toEqual([
      {
        id: "group",
        title: "Group",
        subactions: [
          {
            id: "copy",
            title: "Copy",
            subtitle: "Text",
            image: "doc",
            imageColor: "#f00",
            state: "on",
            attributes: { disabled: true },
          },
          { id: "1", title: "No id", image: "plus" },
        ],
      },
      {
        id: "inline",
        title: "",
        subactions: [{ id: "inline-leaf", title: "Inline leaf", state: "on" }],
      },
      { id: "plain", title: "Plain" },
    ]);
  });
});

describe("findAppBarMenuItem", () => {
  const leaf = (id: string, title = id): AppBarMenuItem => ({ id, title, onPress: () => {} });
  const group = (id: string, items: AppBarMenuItem[]): AppBarMenuItem => ({ id, title: id, items });

  it("finds a leaf beside another", () => {
    const b = leaf("b");
    expect(findAppBarMenuItem([leaf("a"), b], "b")).toBe(b);
  });

  it("finds a leaf inside a group", () => {
    const c = leaf("c");
    expect(findAppBarMenuItem([group("g", [c])], "c")).toBe(c);
  });

  it("never matches a group's own id", () => {
    expect(findAppBarMenuItem([group("g", [leaf("c")])], "g")).toBeUndefined();
  });

  it("returns undefined for a missing id", () => {
    expect(findAppBarMenuItem([leaf("a")], "missing")).toBeUndefined();
  });

  it("returns the first match in depth-first order", () => {
    const nested = leaf("x", "nested");
    const topLevel = leaf("x", "top level");
    expect(findAppBarMenuItem([group("g1", [nested]), topLevel], "x")).toBe(nested);
  });
});
