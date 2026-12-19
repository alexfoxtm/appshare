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

/** One row of a rail menu: shared text and icon. */
interface DuoRailMenuRowBase {
  readonly key: string;
  readonly label: string;
  readonly icon?: MenuActionProps["icon"];
  /** Secondary text: a submenu's current value or an action's explanation. */
  readonly description?: string;
}

/** A row that acts in place, or reports a state no submenu carries. */
export interface DuoRailMenuActionRow extends DuoRailMenuRowBase {
  readonly disabled?: boolean;
  /** A checkmark for the current choice or an enabled toggle. */
  readonly checked?: boolean;
  readonly destructive?: boolean;
  readonly onPress?: () => void;
  readonly actions?: undefined;
}

/** A row that opens a submenu. The native toolbar submenu has no state of its own. */
export interface DuoRailMenuSubmenu extends DuoRailMenuRowBase {
  /** The submenu's rows are drawn inline with its parent instead of after a push. */
  readonly inline?: boolean;
  readonly actions: ReadonlyArray<DuoRailMenuAction>;
  // Action-only fields are rejected on a submenu: iOS cannot draw them there.
  readonly disabled?: never;
  readonly checked?: never;
  readonly destructive?: never;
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
  // Each control keeps its own glass circle, and asks for the vertical axis:
  // this is the Duo's vertical bar, and an automatic item may otherwise stay in
  // the horizontal bar, where the group has no frame per button.
  if (item.type === "menu") {
    return (
      <Toolbar.Menu
        key={key}
        icon={item.icon}
        accessibilityLabel={item.label}
        // No fallback to the label: an untitled menu stays untitled, so the
        // system overflow cannot grow a second copy of the rail's own ⋯ name.
        title={item.title}
        disabled={item.disabled}
        axisBehavior="verticalPreferred"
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
      axisBehavior="verticalPreferred"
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
  /**
   * The screen pins another native bar at the foot of the same edge column
   * (the home tabs). A trailing flexible spacer keeps these items packed under
   * the status area instead of spread down into that bar.
   */
  readonly reserveTrailingSpace?: boolean;
}) {
  return (
    <Toolbar placement="right">
      {renderItem(props.close, "close")}
      {props.actions?.map((item, index) => renderItem(item, `action-${index}`))}
      {renderItem(props.keyboard, "keyboard")}
      {renderItem(props.more, "more")}
      {props.reserveTrailingSpace ? <Toolbar.Spacer key="reserve" flexible /> : null}
    </Toolbar>
  );
}
