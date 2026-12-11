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

  // One listener retains a terminal event even when no subscription (and no
  // onClosed listener) existed when the transport ended.
  const ended = new Set<string>();
  const released = new Set<string>();
  const waiting = new Map<string, Set<() => void>>();
  native.addListener("onEvent", (event) => {
    if (event.subscription !== SESSION_TERMINAL) return;
    if (!event.event.includes("session-closed")) return;
    // A delayed event for a session that was already released must not
    // recreate a retained entry.
    if (released.has(event.session)) return;
    ended.add(event.session);
    const listeners = waiting.get(event.session);
    waiting.delete(event.session);
    for (const listener of listeners ?? []) listener();
  });

  cached = {
    open: (request) => native.open(request),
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
      if (released.has(session)) return () => {};
      if (ended.has(session)) {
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
      released.add(session);
      ended.delete(session);
      waiting.delete(session);
      return native.close(session);
    },
  };
  return cached;
}
