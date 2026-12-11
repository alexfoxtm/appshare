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

let nextSubscription = 0;

/**
 * The AppShare link transport. It is the only producer of session ids in
 * production; without the native module there is no session at all.
 */
export function appShareLink(): AppShareConnection.AppShareNativeSession | undefined {
  const native = requireOptionalNativeModule<AppShareLinkModule>("AppShareLink");
  if (native === null) return undefined;
  return {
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
    close: (session) => native.close(session),
  };
}
