import type { MenuComponentRef, MenuView } from "@react-native-menu/menu";
import type { ComponentProps, ReactNode, Ref } from "react";
import type { AccessibilityProps } from "react-native";

export type MenuProps = Omit<ComponentProps<typeof MenuView>, "children" | "themeVariant"> &
  Pick<AccessibilityProps, "accessible" | "accessibilityLabel" | "accessibilityRole"> & {
    readonly children: ReactNode;
    readonly className?: string;
    /**
     * The native anchor, for a trigger that opens the menu itself
     * (`show()`) instead of letting the anchor own the touch.
     */
    readonly menuRef?: Ref<MenuComponentRef>;
  };
