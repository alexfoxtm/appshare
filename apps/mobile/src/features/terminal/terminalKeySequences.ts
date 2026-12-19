/**
 * The Terminal strip's exact bytes, modifiers and fitted grid: arrows are
 * SS3 while DECCKM (application cursor keys) is on, CSI otherwise, and a
 * modified arrow is CSI 1;<mod> in both modes.
 */

export type TerminalStripKey =
  | "up"
  | "down"
  | "left"
  | "right"
  | "esc"
  | "tab"
  | "tilde"
  | "pipe"
  | "slash"
  | "dash";

/** DECCKM: the terminal's application cursor keys mode, off or on. */
export type TerminalCursorKeysMode = "normal" | "application";

/** The one-shot modifiers the strip can latch. */
export type TerminalModifier = "ctrl" | "meta";

export type ModifiedTerminalInput =
  | { readonly kind: "write"; readonly data: string }
  | { readonly kind: "paste" };

const ARROW_FINAL = { up: "A", down: "B", right: "C", left: "D" } as const;

const FIXED_KEYS: Readonly<
  Record<Exclude<TerminalStripKey, "up" | "down" | "left" | "right">, string>
> = {
  esc: "\u001b",
  tab: "\t",
  tilde: "~",
  pipe: "|",
  slash: "/",
  dash: "-",
};

/** The unmodified bytes for one strip key, following the cursor keys mode. */
export function stripKeySequence(
  key: TerminalStripKey,
  cursorKeys: TerminalCursorKeysMode = "normal",
): string {
  switch (key) {
    case "up":
    case "down":
    case "left":
    case "right": {
      const final = ARROW_FINAL[key];
      return cursorKeys === "application" ? `\u001bO${final}` : `\u001b[${final}`;
    }
    default:
      return FIXED_KEYS[key];
  }
}

/** One latched modifier press: a second press of the same key releases it. */
export function toggleTerminalModifier(
  current: TerminalModifier | null,
  pressed: TerminalModifier,
): TerminalModifier | null {
  return current === pressed ? null : pressed;
}

/** Read the latch for the next key; the latch is empty afterwards. */
export function takeTerminalModifier(current: TerminalModifier | null): {
  readonly modifier: TerminalModifier | null;
  readonly next: TerminalModifier | null;
} {
  return { modifier: current, next: null };
}

/**
 * The modifier one toolbar send carries. A hold pins the modifier it started
 * with for every repeat; an ordinary tap spends the one-shot latch.
 */
export function takeTerminalSendModifier(input: {
  readonly pending: TerminalModifier | null;
  /** Present on a hold's repeat: the modifier captured at its start. */
  readonly hold?: TerminalModifier | null | undefined;
}): {
  readonly modifier: TerminalModifier | null;
  readonly next: TerminalModifier | null;
} {
  if (input.hold !== undefined) {
    return { modifier: input.hold, next: null };
  }
  return takeTerminalModifier(input.pending);
}

const ARROW_SEQUENCE = /^\u001b(?:\[|O)([ABCD])$/;

/**
 * Apply the one-shot modifier to the next key's bytes. Arrows keep CSI and
 * gain the modifier parameter in either cursor keys mode; Ctrl uses the
 * control mapping and Meta one ESC prefix. Cmd/Ctrl+V on a Mac is the host
 * paste chord, never a forwarded key.
 */
export function applyTerminalModifier(input: {
  readonly data: string;
  readonly modifier: TerminalModifier;
  readonly hostPlatform?: "mac" | "linux" | "windows" | "unknown";
}): ModifiedTerminalInput {
  const pasteModifier = input.hostPlatform === "mac" ? "meta" : "ctrl";
  if (input.modifier === pasteModifier && input.data.toLowerCase() === "v") {
    return { kind: "paste" };
  }

  const arrow = ARROW_SEQUENCE.exec(input.data);
  if (arrow) {
    return { kind: "write", data: `\u001b[1;${input.modifier === "ctrl" ? 5 : 3}${arrow[1]}` };
  }

  return {
    kind: "write",
    data: input.modifier === "ctrl" ? applyCtrlModifier(input.data) : `\u001b${input.data}`,
  };
}

/** The legacy Ctrl encoding: a letter becomes its C0 byte, controls as xterm. */
export function applyCtrlModifier(input: string): string {
  const firstCharacter = input[0];
  if (!firstCharacter) {
    return input;
  }

  const lowerCharacter = firstCharacter.toLowerCase();
  if (lowerCharacter >= "a" && lowerCharacter <= "z") {
    return String.fromCharCode(lowerCharacter.charCodeAt(0) - 96);
  }

  if (firstCharacter === "@" || firstCharacter === " ") return "\u0000";
  if (firstCharacter === "[") return "\u001b";
  if (firstCharacter === "\\") return "\u001c";
  if (firstCharacter === "]") return "\u001d";
  if (firstCharacter === "^") return "\u001e";
  if (firstCharacter === "_") return "\u001f";
  if (firstCharacter === "?") return "\u007f";

  return input;
}

export interface TerminalGridSize {
  readonly cols: number;
  readonly rows: number;
}

/**
 * The grid a terminal area of this many points fits at this font size. The
 * cell is a monospace estimate (0.62 em wide, 1.35 em tall), clamped to the
 * range the terminal wire accepts.
 */
export function terminalGridSizeForArea(input: {
  readonly width: number;
  readonly height: number;
  readonly fontSize: number;
}): TerminalGridSize {
  const cellWidth = input.fontSize * 0.62;
  const cellHeight = input.fontSize * 1.35;
  return {
    cols: Math.max(20, Math.min(400, Math.floor(input.width / cellWidth))),
    rows: Math.max(5, Math.min(200, Math.floor(input.height / cellHeight))),
  };
}
