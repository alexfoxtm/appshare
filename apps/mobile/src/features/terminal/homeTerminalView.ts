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

export type TerminalKey = Exclude<TerminalToolbarAction["key"], "alt"> | "keyboard";

export type TerminalStatus = Readonly<{
  owner: string;
  phase: TerminalPhase;
  modifier?: PendingModifier | "none";
}>;

interface HomeTerminalModule {
  reserveHomeTerminal(owner: string, macId: string, revision: string): boolean;
  cancelHomeTerminal(owner: string): void;
  sendHomeTerminalKey(owner: string, sequence: number, key: TerminalKey): Promise<boolean>;
}

export interface HomeTerminalViewProps extends ViewProps {
  /** All three fields travel as one dictionary so they update atomically. */
  readonly selection: TerminalSelection;
  /**
   * False while no route shows this session. It gates input, IME and
   * accessibility only; the view stays attached and the session keeps running.
   */
  readonly viewerActive?: boolean;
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
  return { owner, phase: phase as TerminalPhase, ...(modifier ? { modifier } : {}) };
}
