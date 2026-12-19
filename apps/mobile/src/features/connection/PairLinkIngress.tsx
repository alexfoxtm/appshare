import { errorDisplayMessage } from "@t3tools/client-runtime/errors";
import { useGT } from "gt-react-native";
import * as Cause from "effect/Cause";
import { AsyncResult } from "effect/reactivity";
import { useEffect, useLayoutEffect, useRef } from "react";
import { Linking } from "react-native";

import * as Dialog from "../../components/ui/Dialog";
import { registerPairing } from "../../connection/onboarding";
import { m } from "../../i18n/messages";
import { useAtomCommand } from "../../state/use-atom-command";
import { pairLinkRequest } from "./pair-link";

/**
 * The app's `appshare://pair` entry point. A link that cannot be read says
 * why; a readable one asks first. It never writes the pairing state owned by
 * Add Mac, so a bad link cannot replace a pairing that is already running.
 */
export function PairLinkIngress() {
  const gt = useGT();
  const register = useAtomCommand(registerPairing, { reportFailure: false });
  const handle = useRef<(url: string) => void>(() => {});
  // iOS may report the launch URL through both getInitialURL and the first
  // event. Remember recent links instead of confirming the same one twice.
  const seen = useRef(new Map<string, number>());

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the once-mounted link listener on this render's command and copy
  useLayoutEffect(() => {
    handle.current = (url) => {
      const now = Date.now();
      const previous = seen.current.get(url);
      if (previous !== undefined && now - previous < 2_000) return;
      if (seen.current.size > 8) seen.current.clear();
      seen.current.set(url, now);

      const request = pairLinkRequest(url);
      if (request.kind === "ignore") return;
      if (request.kind === "invalid") {
        Dialog.alert(gt`That pairing link isn't valid`, request.message);
        return;
      }
      Dialog.confirm({
        title: gt`Pair with this Mac?`,
        message: gt`This pairs with the Mac at ${{ host: request.host }}.`,
        confirmText: gt`Pair`,
        onConfirm: () => {
          void register({ pairingUrl: request.pairingUrl }).then((result) => {
            if (AsyncResult.isSuccess(result)) {
              Dialog.alert(gt`Paired`, gt`The Mac is in your saved Macs.`);
              return;
            }
            const error = Cause.squash(result.cause);
            Dialog.alert(
              gt`Couldn't pair`,
              errorDisplayMessage(error, m) ?? gt`The pairing didn't finish. Try again.`,
            );
          });
        },
      });
    };
  });

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the iOS link subscription in step with the app while it is mounted
  useEffect(() => {
    let live = true;
    const receive = (url: string) => {
      if (live) handle.current(url);
    };
    void Linking.getInitialURL().then(
      (url) => {
        if (url != null) receive(url);
      },
      () => {
        // No launch URL: a later link still arrives through the listener.
      },
    );
    const subscription = Linking.addEventListener("url", (event) => {
      if (event.url !== undefined) receive(event.url);
    });
    return () => {
      live = false;
      subscription.remove();
    };
  }, []);

  return null;
}
