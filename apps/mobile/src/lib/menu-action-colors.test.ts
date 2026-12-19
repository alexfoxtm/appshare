import type { MenuAction } from "@react-native-menu/menu";
import { describe, expect, it } from "vite-plus/test";

import { withMenuActionIconColors } from "./menu-action-colors";

const colors = {
  icon: "#111111",
  destructiveIcon: "#ff0000",
} satisfies Parameters<typeof withMenuActionIconColors>[1];

const cases: ReadonlyArray<
  readonly [name: string, actions: readonly MenuAction[], expected: MenuAction[]]
> = [
  ["no actions", [], []],
  ["an action without an image", [{ title: "Plain" }], [{ title: "Plain" }]],
  [
    "an image without a color",
    [{ title: "Icon", image: "plus" }],
    [{ title: "Icon", image: "plus", imageColor: "#111111" }],
  ],
  [
    "a destructive image",
    [{ title: "Delete", image: "trash", attributes: { destructive: true } }],
    [{ title: "Delete", image: "trash", attributes: { destructive: true }, imageColor: "#ff0000" }],
  ],
  [
    "a non-destructive image",
    [{ title: "Edit", image: "pencil", attributes: { destructive: false } }],
    [{ title: "Edit", image: "pencil", attributes: { destructive: false }, imageColor: "#111111" }],
  ],
  [
    "an image with an existing color",
    [{ title: "Share", image: "square.and.arrow.up", imageColor: "#00ff00" }],
    [{ title: "Share", image: "square.and.arrow.up", imageColor: "#00ff00" }],
  ],
  [
    "subactions filled recursively",
    [
      {
        title: "More",
        image: "ellipsis",
        subactions: [
          { title: "Child", image: "pencil" },
          {
            title: "Nested",
            subactions: [{ title: "Delete", image: "trash", attributes: { destructive: true } }],
          },
        ],
      },
    ],
    [
      {
        title: "More",
        image: "ellipsis",
        imageColor: "#111111",
        subactions: [
          { title: "Child", image: "pencil", imageColor: "#111111" },
          {
            title: "Nested",
            subactions: [
              {
                title: "Delete",
                image: "trash",
                attributes: { destructive: true },
                imageColor: "#ff0000",
              },
            ],
          },
        ],
      },
    ],
  ],
];

describe("withMenuActionIconColors", () => {
  it.each(cases)("%s", (_name, actions, expected) => {
    expect(withMenuActionIconColors(actions, colors)).toStrictEqual(expected);
  });

  it("does not mutate the input action", () => {
    const action: MenuAction = { title: "Icon", image: "plus" };

    withMenuActionIconColors([action], colors);

    expect(action.imageColor).toBeUndefined();
  });
});
