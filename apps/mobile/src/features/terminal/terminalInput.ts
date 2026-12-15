import type { ExecutionEnvironmentPlatformOs } from "@t3tools/contracts";

import {
  applyTerminalModifier,
  type ModifiedTerminalInput,
  type TerminalModifier,
} from "./terminalKeySequences";

export type { ModifiedTerminalInput };

export type PendingModifier = TerminalModifier;
export type HostPlatform = "mac" | "linux" | "windows" | "unknown";

const UNSAFE_PASTE_BYTES = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g;

/** Use the device clipboard for host paste chords; forwarding Ctrl+V to PowerShell pastes the host clipboard. */
export function resolveModifiedTerminalInput(input: {
  readonly data: string;
  readonly modifier: PendingModifier;
  readonly hostPlatform: HostPlatform;
}): ModifiedTerminalInput {
  return applyTerminalModifier({
    data: input.data,
    modifier: input.modifier,
    hostPlatform: input.hostPlatform,
  });
}

/** No DECSET 2004 state, so omit bracket markers. Strip unsafe controls and use CR; raw-mode TUIs read LF as Ctrl+J. */
export function encodeTerminalPaste(text: string): string {
  return text.replace(UNSAFE_PASTE_BYTES, " ").replace(/\r\n|\n/g, "\r");
}

/** Returns null for unknown OSes so callers can try weaker signals. */
export function hostPlatformFromOs(os: ExecutionEnvironmentPlatformOs | null): HostPlatform | null {
  if (os === "darwin") return "mac";
  if (os === "linux") return "linux";
  if (os === "windows") return "windows";
  return null;
}
