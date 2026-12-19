/**
 * The frozen native contract for sending photos and files to a saved Mac
 * (lane J of r13-send-files-design/final.md). The screen and both native
 * sides build against these types; change one only with the design page.
 */

/** The most picks one run holds; iOS `HomeFilesLimits.maxFiles` and Android `HomeFileWire.MAX_FILES` enforce the same cap. */
export const SEND_FILES_MAX_FILES = 50;

export type SendItemState = "preparing" | "ready" | "sending" | "sent" | "failed" | "unconfirmed";

export type SendItemReason = "unreadable" | "changed" | "too-large" | "refused" | "no-answer";

export interface SendItem {
  id: string;
  name: string;
  bytes: number | null;
  state: SendItemState;
  sentBytes: number;
  savedName?: string;
  reason?: SendItemReason;
}

export type SendLink =
  | "connecting"
  | "ready"
  | "not-allowed"
  | "locked"
  | "unreachable"
  | "outdated"
  | "blocked-by-mirror"
  | "blocked-by-terminal"
  | "closed";

export type SendStop =
  | "cancelled"
  | "stopped-on-mac"
  | "lost"
  | "locked"
  | "not-allowed"
  | "no-room"
  | "cant-save"
  | "busy"
  | "rate-limited"
  | "background";

/** A full snapshot. Progress is at most 4 a second; state changes arrive at once. */
export interface HomeFilesEvent {
  owner: number;
  link: SendLink;
  sending: boolean;
  stop?: SendStop;
  folder?: string;
  items: SendItem[];
}

export interface SendFilesNativeEvents {
  homeFiles: (event: HomeFilesEvent) => void;
}

/**
 * The native methods on `AppShareMirror`. Picks belong to the owner token and
 * survive a lost link, not process death; `closeHomeFiles` deletes this run's
 * copies.
 */
export interface SendFilesNativeModule {
  openHomeFiles(owner: number, macId: string, revision: string): void;
  pickHomeFiles(
    owner: number,
    source: "photos" | "files",
  ): Promise<{ added: number; refused: number }>;
  /**
   * Android only: take the files of one drop into this run and answer the new
   * rows' ids, oldest first. Empty when the drop is gone or the run is not open.
   */
  adoptHomeFileDrop?(owner: number, token: string): Promise<string[]>;
  /** Android only: close a drop nobody adopted. */
  discardHomeFileDrop?(token: string): void;
  removeHomeFile(owner: number, id: string): void;
  sendHomeFiles(owner: number, ids: string[]): void;
  stopHomeFiles(owner: number): void;
  closeHomeFiles(owner: number): void;
  addListener<E extends keyof SendFilesNativeEvents>(
    eventName: E,
    listener: SendFilesNativeEvents[E],
  ): { remove: () => void };
}
