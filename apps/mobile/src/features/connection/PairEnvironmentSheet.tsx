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
    if (scanning || anchorTag === null) return;
    // Captured once: a tag that is lost mid-flight must not be reused.
    const anchorTagForCall = anchorTag;
    setScanning(true);
    setError(null);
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
    setScanning(false);
    if (AsyncResult.isSuccess(result)) {
      props.onClose();
      return;
    }
    const cause = Cause.squash(result.cause);
    if (Schema.is(AppShareConnection.AppShareError)(cause)) {
      const text = appSharePairingErrorText(cause.code);
      if (text !== null) setError(text);
      return;
    }
    // The native screen saved the Mac before the JS record failed. The native
    // record is the authority: never claim it is connected, and leave the next
    // reconciliation for the recovery design.
    setError(m(msg("Your Mac is saved on this device but wasn't added. Scan again to finish.")));
  };

  return (
    <Sheet title={gt`Add environment`} onClose={props.onClose} dismissDisabled={scanning}>
      <View collapsable={false} className="gap-5 bg-sheet-solid p-5">
        {scanAvailable ? (
          <View collapsable={false} className="gap-2">
            <Button
              disabled={scanning || anchorTag === null}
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
            {PairingAnchor === null ? null : (
              <PairingAnchor
                collapsable={false}
                onLayout={() => readAnchorTag(anchorRef.current)}
                ref={(node) => {
                  anchorRef.current = node;
                  readAnchorTag(node);
                }}
                style={{ position: "absolute", width: 1, height: 1 }}
              />
            )}
          </View>
        ) : (
          <Text className="text-sm leading-5 text-foreground-muted">
            <T>Pair this device from your Mac.</T>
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
