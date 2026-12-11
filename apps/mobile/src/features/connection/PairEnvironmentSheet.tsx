import { AppShareConnection } from "@t3tools/client-runtime/connection";
import * as Cause from "effect/Cause";
import * as Schema from "effect/Schema";
import { AsyncResult } from "effect/reactivity";
import { T, msg, useGT } from "gt-react-native";
import { useCallback, useRef, useState } from "react";
import { findNodeHandle, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { scanPairing } from "../../connection/onboarding";
import { isAppSharePairingAvailable } from "../../connection/runtime";
import { m } from "../../i18n/messages";
import { useAtomCommand } from "../../state/use-atom-command";
import { PairingAnchor, isPairingAnchorTag } from "./PairingAnchor";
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
  const anchorRef = useRef<unknown>(null);
  // A ref, not state: two presses in one frame must not both reach the command.
  const scanningRef = useRef(false);
  const [anchorTag, setAnchorTag] = useState<number | null>(null);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<string | null>(null);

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
      if (AsyncResult.isSuccess(result)) {
        if (result.value._tag === "registered") {
          props.onClose();
        } else if (result.value._tag === "not-added") {
          setError(
            m(
              msg`Your Mac is saved on this device but wasn't added. Ask your Mac for a new code and scan again.`,
            ),
          );
        } else {
          setError(
            m(
              msg`Your Mac is saved and added, but setup didn't finish. Check Connections, then ask your Mac for a new code and scan again.`,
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
