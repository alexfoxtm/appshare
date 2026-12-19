/**
 * The one iPhone Duo rail: the system's vertical toolbar on the trailing edge.
 * UIKit owns the material, the width and the placement; this component owns
 * the order every screen shares - close/back first, the screen's own actions,
 * then keyboard and More at the foot - so no screen can drift from another.
 */

import type { ComponentProps } from "react";

import { Toolbar } from "./Toolbar";

type ButtonProps = ComponentProps<typeof Toolbar.Button>;
type MenuProps = ComponentProps<typeof Toolbar.Menu>;
type MenuActionProps = ComponentProps<typeof Toolbar.MenuAction>;

/** A plain rail control. */
export interface DuoRailButton {
  readonly type?: "button";
  readonly icon: ButtonProps["icon"];
  readonly label: string;
  readonly onPress: () => void;
  readonly disabled?: boolean;
  readonly tintColor?: ButtonProps["tintColor"];
  readonly variant?: ButtonProps["variant"];
  readonly visibilityPriority?: ButtonProps["visibilityPriority"];
}

/** A rail control that opens the system menu instead of acting directly. */
export interface DuoRailMenu {
  readonly type: "menu";
  readonly icon: MenuProps["icon"];
  readonly label: string;
  readonly title?: string;
  readonly disabled?: boolean;
  readonly actions: ReadonlyArray<{
    readonly key: string;
    readonly label: string;
    readonly icon?: MenuActionProps["icon"];
    readonly disabled?: boolean;
    readonly onPress: () => void;
  }>;
}

export type DuoRailItem = DuoRailButton | DuoRailMenu;
/** An optional slot: undefined, false and null leave it empty. */
export type DuoRailSlot = DuoRailItem | null | false | undefined;

function renderItem(item: DuoRailSlot, key: string) {
  if (!item) return null;
  if (item.type === "menu") {
    return (
      <Toolbar.Menu
        key={key}
        icon={item.icon}
        accessibilityLabel={item.label}
        title={item.title ?? item.label}
        disabled={item.disabled}
      >
        {item.actions.map((action) => (
          <Toolbar.MenuAction
            key={action.key}
            icon={action.icon}
            disabled={action.disabled}
            onPress={action.onPress}
          >
            {action.label}
          </Toolbar.MenuAction>
        ))}
      </Toolbar.Menu>
    );
  }
  return (
    <Toolbar.Button
      key={key}
      icon={item.icon}
      accessibilityLabel={item.label}
      onPress={item.onPress}
      disabled={item.disabled}
      tintColor={item.tintColor}
      variant={item.variant}
      visibilityPriority={item.visibilityPriority}
    />
  );
}

/**
 * The shared Duo rail. Order is fixed by the slots, never by a call site:
 * `close` leads at the top, `actions` fill the middle, `keyboard` comes next
 * and `more` is always last, so the system's overflow grows from the bottom.
 */
export function DuoRail(props: {
  /** Close, or Back on a screen that leaves rather than disconnects. */
  readonly close?: DuoRailSlot;
  /** The screen's own controls, in their order. */
  readonly actions?: ReadonlyArray<DuoRailSlot>;
  readonly keyboard?: DuoRailSlot;
  readonly more?: DuoRailSlot;
}) {
  return (
    <Toolbar placement="right">
      {renderItem(props.close, "close")}
      {props.actions?.map((item, index) => renderItem(item, `action-${index}`))}
      {renderItem(props.keyboard, "keyboard")}
      {renderItem(props.more, "more")}
    </Toolbar>
  );
}
