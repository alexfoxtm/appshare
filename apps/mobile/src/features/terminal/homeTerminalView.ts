import type { NativeSyntheticEvent, ViewProps } from "react-native";
import { requireNativeView, requireOptionalNativeModule } from "expo";

import type { TerminalToolbarAction } from "./TerminalAccessory";
import type { PendingModifier } from "./terminalInput";
import type { TerminalSelection } from "../connection/terminalSelection";

const MODULE_NAME = "AppShareMirror";
const VIEW_NAME = "HomeTerminal";

/** Lifecycle the native Terminal owner reports for exactly one owner. */
export type TerminalPhase =
  | "connecting"
  | "waiting"
  | "opening"
  | "ready"
  | "ended"
  | "unavailable"
  | "closed"
  | "failed";

export type TerminalKey = Exclude<TerminalToolbarAction["key"], "alt"> | "keyboard" | "paste";

type TerminalInputPresentation = Readonly<{
  state: "active" | "suspended";
  generation: number;
}>;

export type TerminalStatus = Readonly<{
  owner: string;
  phase: TerminalPhase;
  modifier?: PendingModifier | "none";
  input?: TerminalInputPresentation;
  /**
   * The native grid's real cell height in dp (points on iOS). The mask
   * budgets with it instead of its 1.35 em estimate.
   */
  cellHeight?: number;
}>;

interface HomeTerminalModule {
  reserveHomeTerminal(owner: string, macId: string, revision: string): boolean;
  cancelHomeTerminal(owner: string): void;
  sendHomeTerminalKey(owner: string, sequence: number, key: TerminalKey): Promise<boolean>;
  sendHomeTerminalKeyForPresentation?(
    owner: string,
    sequence: number,
    key: TerminalKey,
    generation: number,
  ): Promise<boolean>;
  currentHomeTerminalInputPresentation?(owner: string): Promise<unknown>;
  /**
   * Holds the native 120s foreground bound while an owned confirmation dialog
   * owns window focus. Each opening passes its own token; native ignores a
   * release from any other opening.
   */
  holdHomeTerminalConfirmation?(owner: string, token: number, held: boolean): void;
}

export interface HomeTerminalViewProps extends ViewProps {
  /** All three fields travel as one dictionary so they update atomically. */
  readonly selection: TerminalSelection;
  /**
   * Whether a route currently shows this session. False gates input, IME and
   * accessibility only: the attachment stays mounted and the shell keeps
   * running while another route covers it.
   */
  readonly viewerActive?: boolean;
  /**
   * The readable margin the renderer keeps on its leading edge, in points.
   * Applied inside the native surface so text, cursor and selection share one
   * origin; each side is its own inset, never a symmetric padding.
   */
  readonly contentInsetLeft?: number;
  /**
   * The readable margin the renderer keeps above its first row, in points.
   * Applied inside the native surface, like the leading inset.
   */
  readonly contentInsetTop?: number;
  readonly terminalStyle: {
    readonly appearanceScheme: "light" | "dark";
    readonly backgroundColor: string;
    readonly foregroundColor: string;
    readonly mutedForegroundColor: string;
    readonly fontFamily: string;
    readonly fontSize: number;
    readonly themeConfig: string;
  };
  readonly onStatus?: (event: NativeSyntheticEvent<TerminalStatus>) => void;
}

const PHASES: ReadonlyArray<TerminalPhase> = [
  "connecting",
  "waiting",
  "opening",
  "ready",
  "ended",
  "unavailable",
  "closed",
  "failed",
];

interface ExpoGlobalWithViewConfig {
  readonly expo?: {
    getViewConfig?: (moduleName: string, viewName?: string) => unknown;
  };
}

export function resolveHomeTerminal() {
  try {
    const module = requireOptionalNativeModule<HomeTerminalModule>(MODULE_NAME);
    if (
      !module ||
      typeof module.reserveHomeTerminal !== "function" ||
      typeof module.cancelHomeTerminal !== "function" ||
      typeof module.sendHomeTerminalKey !== "function" ||
      !(globalThis as typeof globalThis & ExpoGlobalWithViewConfig).expo?.getViewConfig?.(
        MODULE_NAME,
        VIEW_NAME,
      )
    ) {
      return null;
    }
    return {
      module,
      View: requireNativeView<HomeTerminalViewProps>(MODULE_NAME, VIEW_NAME),
    };
  } catch {
    return null;
  }
}

/**
 * Accepts only a complete status for an owner this route could have minted.
 * Anything else is dropped, so no native text reaches the UI.
 */
export function readTerminalStatus(value: unknown): TerminalStatus | null {
  if (typeof value !== "object" || value === null) return null;
  const { owner, phase } = value as { owner?: unknown; phase?: unknown };
  if (typeof owner !== "string" || owner.length === 0 || owner.length > 96) return null;
  if (typeof phase !== "string" || !PHASES.includes(phase as TerminalPhase)) return null;
  const modifier = "modifier" in value ? value.modifier : undefined;
  if (modifier !== undefined && modifier !== "ctrl" && modifier !== "meta" && modifier !== "none") {
    return null;
  }
  let input: TerminalInputPresentation | undefined;
  if ("input" in value) {
    const candidate = value.input;
    if (
      phase !== "ready" ||
      typeof candidate !== "object" ||
      candidate === null ||
      !("state" in candidate) ||
      (candidate.state !== "active" && candidate.state !== "suspended") ||
      !("generation" in candidate) ||
      typeof candidate.generation !== "number" ||
      !Number.isSafeInteger(candidate.generation) ||
      candidate.generation < 1
    )
      return null;
    input = { state: candidate.state, generation: candidate.generation };
  }
  let cellHeight: number | undefined;
  if ("cellHeight" in value) {
    const candidate = value.cellHeight;
    // A cell the size of the whole screen is not a cell; bounded keeps a
    // corrupt payload from clearing the mask.
    if (
      typeof candidate !== "number" ||
      !Number.isFinite(candidate) ||
      candidate <= 0 ||
      candidate > 200
    )
      return null;
    cellHeight = candidate;
  }
  return {
    owner,
    phase: phase as TerminalPhase,
    ...(modifier ? { modifier } : {}),
    ...(input ? { input } : {}),
    ...(cellHeight !== undefined ? { cellHeight } : {}),
  };
}
