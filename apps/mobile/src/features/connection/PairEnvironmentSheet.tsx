import { AppShareConnection } from "@t3tools/client-runtime/connection";
import * as Cause from "effect/Cause";
import * as Schema from "effect/Schema";
import { AsyncResult } from "effect/reactivity";
import { T, msg, useGT } from "gt-react-native";
import { useCallback, useEffect, useRef, useState } from "react";
import { findNodeHandle, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { scanPairing } from "../../connection/onboarding";
import { isAppSharePairingAvailable } from "../../connection/runtime";
import { m } from "../../i18n/messages";
import { useAtomCommand } from "../../state/use-atom-command";
import { PairingAnchor, isPairingAnchorTag, newMountToken } from "./PairingAnchor";
import { appSharePairingErrorText } from "./pairing";

const isAppShareError = Schema.is(AppShareConnection.AppShareError);

/**
 * Pairs this app with a Mac through the native scan screen. There is no text
 * ingress: the QR payload, the comparison digits and the answer stay native,
 * and JS only passes safe copy out and reads the canonical envelope in.
 */
export function PairEnvironmentSheet(props: { readonly onClose: () => void }) {
  const gt = useGT();
  const scanAvailable = isAppSharePairingAvailable();
  const scanPairingMutation = useAtomCommand(scanPairing, { reportFailure: false });
  // This mount's identity, never reused. It keys the command and rides the
  // anchor view, so a recycled Fabric tag cannot join or stand in for it.
  const [mountToken] = useState(() => newMountToken());
  const anchorRef = useRef<unknown>(null);
  // A ref, not state: two presses in one frame must not both reach the command.
  const scanningRef = useRef(false);
  const mountedRef = useRef(true);
  const [anchorTag, setAnchorTag] = useState<number | null>(null);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps a ref in step with this mount's lifetime so a held native reply cannot dismiss a newer sheet
  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  // The tag comes from the mounted Fabric view, never from a guess. A view
  // that unmounts or reports anything but a positive int32 disables Scan.
  const readAnchorTag = useCallback((node: unknown) => {
    const tag = node === null ? null : findNodeHandle(node as never);
    setAnchorTag(isPairingAnchorTag(tag) ? tag : null);
  }, []);

  const scan = async () => {
    if (scanningRef.current || anchorTag === null) return;
    scanningRef.current = true;
    // Captured once: a tag that is lost mid-flight must not be reused.
    const anchorTagForCall = anchorTag;
    setScanning(true);
    setError(null);
    try {
      const result = await scanPairingMutation({
        anchorTag: anchorTagForCall,
        mountToken,
        copy: {
          screenTitle: gt`Pair a Mac`,
          cancel: gt`Cancel`,
          done: gt`Done`,
          compareCaption: gt`Pair only if both screens show the same six digits. Accept here and on your Mac.`,
          codesMatch: gt`Codes Match`,
          dontMatch: gt`Don't Match`,
          succeededBody: gt`This Mac is saved. You can close this screen.`,
          failedBody: gt`Pairing didn't finish. Try again, or cancel.`,
        },
      });
      // A completion that arrives after this sheet unmounted must not close
      // a newer sheet that the parent may have opened.
      if (!mountedRef.current) return;
      if (AsyncResult.isSuccess(result)) {
        if (result.value._tag === "registered") {
          props.onClose();
        } else if (result.value._tag === "not-added") {
          setError(
            m(
              msg`Your Mac is saved on this device but wasn't added. Ask your Mac for a new code and scan again.`,
            ),
          );
        } else if (result.value._tag === "skipped") {
          setError(
            m(
              msg`Your Mac is saved, but this connection is managed by the platform and wasn't added here.`,
            ),
          );
        } else {
          setError(
            m(
              msg`Your Mac is saved and listed here, but setup didn't finish. Check Connections, then ask your Mac for a new code and scan again.`,
            ),
          );
        }
        return;
      }
      // An interrupt settles nothing: the native screen may still be up.
      if (Cause.hasInterruptsOnly(result.cause)) return;
      const cause = Cause.squash(result.cause);
      if (isAppShareError(cause)) {
        const text = appSharePairingErrorText(cause.code);
        if (text !== null) setError(text);
        return;
      }
      setError(m(msg("Pairing didn't finish. Try again.")));
    } finally {
      scanningRef.current = false;
      setScanning(false);
    }
  };

  return (
    <Sheet title={gt`Add environment`} onClose={props.onClose} dismissDisabled={scanning}>
      <View collapsable={false} className="gap-5 bg-sheet-solid p-5">
        {PairingAnchor === null ? null : (
          <PairingAnchor
            collapsable={false}
            onLayout={() => readAnchorTag(anchorRef.current)}
            pointerEvents="none"
            ref={(node) => {
              anchorRef.current = node;
              readAnchorTag(node);
            }}
            style={{ position: "absolute", width: 1, height: 1 }}
            testID={mountToken}
          />
        )}
        {scanAvailable && (scanning || anchorTag !== null) ? (
          <View collapsable={false} className="gap-2">
            <Button
              disabled={scanning}
              fullWidth
              icon="qrcode.viewfinder"
              label={scanning ? gt`Opening scanner` : gt`Scan your Mac's code`}
              loading={scanning}
              onPress={() => {
                void scan();
              }}
              tone="primary"
            />
            <Text className="text-sm leading-5 text-foreground-muted">
              <T>
                Pair with the code on your Mac's screen. The code stays in the scanner and never
                enters the app.
              </T>
            </Text>
          </View>
        ) : (
          <Text className="text-sm leading-5 text-foreground-muted">
            {scanAvailable ? (
              <T>The scanner isn't ready.</T>
            ) : (
              <T>Pairing isn't available in this build.</T>
            )}
          </Text>
        )}
        {error === null ? null : (
          <Text accessibilityLiveRegion="polite" className="text-sm text-danger-foreground">
            {error}
          </Text>
        )}
      </View>
    </Sheet>
  );
}
