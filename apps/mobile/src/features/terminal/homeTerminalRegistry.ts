import type { TerminalSelection } from "../connection/terminalSelection";
import type { TerminalKey, TerminalPhase, TerminalStatus } from "./homeTerminalView";
import type { PendingModifier } from "./terminalInput";

/**
 * The one live Home Terminal, kept above the navigator so a route change never
 * unmounts the native view. Keyed by Mac and revision: the same key reattaches
 * without reserving again; a different key is refused, never stolen.
 */

export type TerminalRect = Readonly<{ x: number; y: number; width: number; height: number }>;

/** The native pieces the registry may touch; tests substitute a fake. */
export interface HomeTerminalNative {
  readonly available: boolean;
  reserve(owner: string, macId: string, revision: string): boolean;
  cancel(owner: string): void;
  sendKey(owner: string, sequence: number, key: TerminalKey): Promise<boolean>;
}

export type TerminalSession = Readonly<{
  key: string;
  macId: string;
  revision: string;
  owner: string;
  phase: TerminalPhase;
  modifier?: PendingModifier | "none";
  /** True only while a route for this session is focused and interactive. */
  viewerActive: boolean;
  /** Exact content rect once the controller measured it; admission waits for it. */
  rect: TerminalRect | null;
  /** True once the native owner was reserved. */
  reserved: boolean;
}>;

export type EndedTerminal = Readonly<{ key: string; phase: TerminalPhase }>;

export type HomeTerminalSnapshot = Readonly<{
  session: TerminalSession | null;
  ended: EndedTerminal | null;
}>;

export type OpenTerminalResult =
  | Readonly<{ kind: "opened"; owner: string; resumed: boolean }>
  | Readonly<{ kind: "refused"; reason: "another-terminal" }>
  | Readonly<{ kind: "unavailable" }>;

const FINAL_PHASES: ReadonlySet<TerminalPhase> = new Set([
  "ended",
  "unavailable",
  "closed",
  "failed",
]);

const PHASE_RANK: Readonly<Record<TerminalPhase, number>> = {
  connecting: 0,
  waiting: 1,
  opening: 2,
  ready: 3,
  ended: 4,
  unavailable: 4,
  closed: 4,
  failed: 4,
};

export function terminalKey(selection: Pick<TerminalSelection, "macId" | "revision">): string {
  return `${selection.macId}:${selection.revision}`;
}

function isFinalTerminalPhase(phase: TerminalPhase): boolean {
  return FINAL_PHASES.has(phase);
}

type MutableSession = {
  key: string;
  macId: string;
  revision: string;
  owner: string;
  phase: TerminalPhase;
  modifier?: PendingModifier | "none";
  viewerActive: boolean;
  rect: TerminalRect | null;
  reserved: boolean;
  sequence: number;
};

export class HomeTerminalRegistry {
  private session: MutableSession | null = null;
  private ended: EndedTerminal | null = null;
  private snapshot: HomeTerminalSnapshot = Object.freeze({ session: null, ended: null });
  private readonly listeners = new Set<() => void>();

  constructor(private readonly native: HomeTerminalNative) {}

  readonly subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  };

  readonly getSnapshot = (): HomeTerminalSnapshot => this.snapshot;

  /** A press for one Mac and revision. The same key resumes; another key is refused. */
  open(selection: TerminalSelection): OpenTerminalResult {
    const key = terminalKey(selection);
    const current = this.session;
    if (current) {
      if (current.key === key) {
        current.viewerActive = true;
        this.publish();
        return { kind: "opened", owner: current.owner, resumed: true };
      }
      // A pending entry holds nothing native; the newest press replaces it.
      if (current.reserved) return { kind: "refused", reason: "another-terminal" };
      this.session = null;
    }
    if (!this.native.available) return { kind: "unavailable" };
    this.ended = null;
    this.session = {
      key,
      macId: selection.macId,
      revision: selection.revision,
      owner: selection.owner,
      phase: "connecting",
      viewerActive: true,
      rect: null,
      reserved: false,
      sequence: 0,
    };
    this.publish();
    return { kind: "opened", owner: selection.owner, resumed: false };
  }

  /** The owning route is interactive again: allow input and IME. */
  attach(owner: string): void {
    const session = this.exact(owner);
    if (!session || session.viewerActive) return;
    session.viewerActive = true;
    this.publish();
  }

  /** The owning route blurred: gate input without ending, hiding or wiping. */
  detach(owner: string): void {
    const session = this.exact(owner);
    if (!session || !session.viewerActive) return;
    session.viewerActive = false;
    this.publish();
  }

  /**
   * The controller's real content rect. The first usable rect is what admits the
   * native owner, so a route that disappears before measuring reserves nothing.
   */
  setRect(owner: string, rect: TerminalRect): void {
    const session = this.exact(owner);
    if (!session || rect.width <= 0 || rect.height <= 0) return;
    const unchanged =
      session.rect !== null &&
      session.rect.x === rect.x &&
      session.rect.y === rect.y &&
      session.rect.width === rect.width &&
      session.rect.height === rect.height;
    if (unchanged) return;
    session.rect = rect;
    if (!session.reserved) this.reserve(session);
    this.publish();
  }

  /** The explicit user end (trash). The native owner is retired synchronously. */
  end(owner: string): void {
    const session = this.exact(owner);
    if (!session) return;
    this.retire(session, "closed");
  }

  /** One native status event; the provider owns this even while the route is hidden. */
  receiveStatus(status: TerminalStatus): void {
    const session = this.session;
    if (!session || !session.reserved || session.owner !== status.owner) return;
    if (status.phase === "ready" && status.modifier !== undefined) {
      session.modifier = status.modifier;
    }
    if (PHASE_RANK[status.phase] <= PHASE_RANK[session.phase] && status.phase !== "ready") {
      return;
    }
    if (isFinalTerminalPhase(status.phase)) {
      this.retire(session, status.phase);
      return;
    }
    session.phase = status.phase;
    this.publish();
  }

  /** Ordered fixed keys for the exact ready owner. */
  sendKey(owner: string, key: TerminalKey): Promise<boolean> {
    const session = this.exact(owner);
    if (!session || !session.reserved || session.phase !== "ready") {
      return Promise.resolve(false);
    }
    const sequence = ++session.sequence;
    try {
      return this.native.sendKey(owner, sequence, key).catch(() => false);
    } catch {
      return Promise.resolve(false);
    }
  }

  private exact(owner: string): MutableSession | null {
    const session = this.session;
    return session && session.owner === owner ? session : null;
  }

  private reserve(session: MutableSession): void {
    let reserved = false;
    try {
      reserved = this.native.reserve(session.owner, session.macId, session.revision);
    } catch {
      reserved = false;
    }
    if (reserved) {
      session.reserved = true;
      return;
    }
    // Nothing native was admitted; the exact key reports a failed start and a
    // later press for the same Mac may try a fresh owner.
    this.ended = { key: session.key, phase: "failed" };
    this.session = null;
  }

  private retire(session: MutableSession, phase: TerminalPhase): void {
    if (session.reserved) {
      try {
        this.native.cancel(session.owner);
      } catch {
        // Native module invalidation independently tears down its attachment.
      }
    }
    this.ended = { key: session.key, phase };
    this.session = null;
    this.publish();
  }

  private publish(): void {
    const session = this.session;
    this.snapshot = Object.freeze({
      session: session
        ? Object.freeze({
            key: session.key,
            macId: session.macId,
            revision: session.revision,
            owner: session.owner,
            phase: session.phase,
            ...(session.modifier !== undefined ? { modifier: session.modifier } : {}),
            viewerActive: session.viewerActive,
            rect: session.rect,
            reserved: session.reserved,
          })
        : null,
      ended: this.ended,
    });
    for (const listener of this.listeners) listener();
  }
}
