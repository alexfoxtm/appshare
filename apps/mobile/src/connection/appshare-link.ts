import { AppShareConnection } from "@t3tools/client-runtime/connection";
import { requireOptionalNativeModule } from "expo";

interface AppShareLinkEvent {
  readonly session: string;
  readonly subscription: string;
  readonly event: string;
}

interface AppShareLinkModule {
  open(request: string): Promise<string>;
  request(session: string, request: string): Promise<string>;
  subscribe(session: string, subscription: string, request: string): void;
  unsubscribe(session: string, subscription: string): void;
  close(session: string): Promise<string>;
  addListener(
    event: "onEvent",
    listener: (event: AppShareLinkEvent) => void,
  ): { remove(): void };
}

const SESSION_TERMINAL = "";

let nextSubscription = 0;
let cached: AppShareConnection.AppShareNativeSession | null | undefined;

/**
 * The AppShare link transport. It is the only producer of session ids in
 * production; without the native module there is no session at all.
 */
export function appShareLink(): AppShareConnection.AppShareNativeSession | undefined {
  if (cached !== undefined) return cached ?? undefined;
  const native = requireOptionalNativeModule<AppShareLinkModule>("AppShareLink");
  if (native === null) {
    cached = null;
    return undefined;
  }

  // Only live sessions keep state. An EOF that arrives while an open is in
  // flight is buffered until that open names its session, replayed once, and
  // dropped when the session closes.
  const live = new Set<string>();
  const endedOnce = new Set<string>();
  const early = new Set<string>();
  const waiting = new Map<string, Set<() => void>>();
  let pendingOpens = 0;

  // Delivers once to whoever is already waiting, or leaves one replay for the
  // first listener. The event is consumed either way.
  const settle = (session: string) => {
    const listeners = waiting.get(session);
    waiting.delete(session);
    if (listeners !== undefined && listeners.size > 0) {
      for (const listener of listeners) listener();
    } else {
      endedOnce.add(session);
    }
  };

  native.addListener("onEvent", (event) => {
    if (event.subscription !== SESSION_TERMINAL) return;
    if (!event.event.includes("session-closed")) return;
    if (live.has(event.session)) {
      settle(event.session);
    } else if (pendingOpens > 0) {
      early.add(event.session);
    }
    // A delayed event for a released session needs no record: it is ignored.
  });

  cached = {
    open: async (request) => {
      pendingOpens += 1;
      try {
        const reply = await native.open(request);
        try {
          const parsed = JSON.parse(reply) as { ok?: unknown; session?: unknown };
          if (parsed.ok === true && typeof parsed.session === "string") {
            const session = parsed.session;
            live.add(session);
            // Keep only the early event that matches this open's id. Other
            // pending opens keep theirs until the last one settles. A listener
            // may already be attached, so deliver now instead of only replaying.
            if (early.has(session)) {
              early.delete(session);
              settle(session);
            }
          }
        } catch {
          // The seam reports the malformed reply; there is no id to retain.
        }
        return reply;
      } finally {
        pendingOpens -= 1;
        if (pendingOpens === 0) early.clear();
      }
    },
    request: (session, request) => native.request(session, request),
    subscribe: (session, request, listener) => {
      nextSubscription += 1;
      const subscription = `${session}:${nextSubscription}`;
      const events = native.addListener("onEvent", (event) => {
        if (event.session === session && event.subscription === subscription) {
          listener(event.event);
        }
      });
      native.subscribe(session, subscription, request);
      return () => {
        events.remove();
        native.unsubscribe(session, subscription);
      };
    },
    onClosed: (session, listener) => {
      if (endedOnce.has(session)) {
        endedOnce.delete(session);
        listener();
        return () => {};
      }
      const listeners = waiting.get(session) ?? new Set<() => void>();
      listeners.add(listener);
      waiting.set(session, listeners);
      return () => {
        listeners.delete(listener);
        if (listeners.size === 0) waiting.delete(session);
      };
    },
    close: (session) => {
      live.delete(session);
      endedOnce.delete(session);
      waiting.delete(session);
      return native.close(session);
    },
  };
  return cached;
}
