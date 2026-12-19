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

/** One row of a rail menu: an action, or a submenu when it has rows. */
interface DuoRailMenuRow {
  readonly key: string;
  readonly label: string;
  readonly icon?: MenuActionProps["icon"];
  /** Secondary text: a submenu's current value or an action's explanation. */
  readonly description?: string;
}

/** A leaf row: the system can check, disable or mark it destructive. */
export interface DuoRailMenuActionRow extends DuoRailMenuRow {
  readonly disabled?: boolean;
  /** A checkmark for the current choice or an enabled toggle. */
  readonly checked?: boolean;
  readonly destructive?: boolean;
  readonly onPress?: () => void;
  readonly actions?: undefined;
}

/** A submenu: it carries rows, never a leaf's state. */
export interface DuoRailMenuSubmenu extends DuoRailMenuRow {
  readonly destructive?: boolean;
  /** Its rows are drawn inline with this menu instead of after a push. */
  readonly inline?: boolean;
  readonly actions: ReadonlyArray<DuoRailMenuAction>;
  readonly disabled?: never;
  readonly checked?: never;
  readonly onPress?: never;
}

export type DuoRailMenuAction = DuoRailMenuActionRow | DuoRailMenuSubmenu;

/** A rail control that opens the system menu instead of acting directly. */
export interface DuoRailMenu {
  readonly type: "menu";
  readonly icon: MenuProps["icon"];
  readonly label: string;
  readonly title?: string;
  readonly disabled?: boolean;
  readonly actions: ReadonlyArray<DuoRailMenuAction>;
}

export type DuoRailItem = DuoRailButton | DuoRailMenu;
/** An optional slot: undefined, false and null leave it empty. */
export type DuoRailSlot = DuoRailItem | null | false | undefined;

function renderMenuAction(action: DuoRailMenuAction) {
  if (action.actions) {
    return (
      <Toolbar.Menu
        key={action.key}
        title={action.label}
        description={action.description}
        icon={action.icon}
        inline={action.inline}
        destructive={action.destructive}
      >
        {action.actions.map(renderMenuAction)}
      </Toolbar.Menu>
    );
  }
  return (
    <Toolbar.MenuAction
      key={action.key}
      icon={action.icon}
      subtitle={action.description}
      disabled={action.disabled}
      isOn={action.checked}
      destructive={action.destructive}
      onPress={action.onPress}
    >
      {action.label}
    </Toolbar.MenuAction>
  );
}

function renderItem(item: DuoRailSlot, key: string) {
  if (!item) return null;
  // Every rail control carries its own native glass circle: the group never
  // merges into one flat capsule. The system still owns the material.
  if (item.type === "menu") {
    return (
      <Toolbar.Menu
        key={key}
        icon={item.icon}
        accessibilityLabel={item.label}
        title={item.title ?? item.label}
        disabled={item.disabled}
        separateBackground
      >
        {item.actions.map(renderMenuAction)}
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
      separateBackground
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
