import { AppShareConnection } from "@t3tools/client-runtime/connection";
import * as Cause from "effect/Cause";
import * as Schema from "effect/Schema";
import { AsyncResult } from "effect/reactivity";
import { T, msg, useGT } from "gt-react-native";
import { useCallback, useLayoutEffect, useRef, useState } from "react";
import { findNodeHandle, Platform, View } from "react-native";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { scanPairing } from "../../connection/onboarding";
import { isAppSharePairingAvailable } from "../../connection/runtime";
import { m } from "../../i18n/messages";
import { useAtomCommand } from "../../state/use-atom-command";
import { ConnectionScrollView } from "./ConnectionScrollView";
import { PairingAnchor, isPairingAnchorTag, newMountToken } from "./PairingAnchor";
import { appSharePairingErrorText } from "./pairing";

const isAppShareError = Schema.is(AppShareConnection.AppShareError);

export function canScanPairingCode() {
  return PairingAnchor !== null && isAppSharePairingAvailable();
}

export function PairingUnavailable() {
  return (
    <T>Pairing isn't available in this build. Use a version of AppShare that supports pairing.</T>
  );
}

/**
 * Pairs this app with a Mac through the native scan screen. There is no text
 * ingress: the QR payload, the comparison digits and the answer stay native,
 * and JS only passes safe copy out and reads the canonical envelope in.
 */
export function PairEnvironmentSheet(props: {
  readonly onClose: () => void;
  readonly onSaved: () => void;
}) {
  const gt = useGT();
  const scanAvailable = canScanPairingCode();
  const scanPairingMutation = useAtomCommand(scanPairing, { reportFailure: false });
  // This mount's identity, never reused. It keys the command and rides the
  // anchor view, so a recycled Fabric tag cannot join or stand in for it.
  const [mountToken] = useState(() => newMountToken());
  const anchorRef = useRef<unknown>(null);
  // Scan and Close must exclude each other even before the next render.
  const busyRef = useRef(false);
  const mountedRef = useRef(true);
  const [anchorTag, setAnchorTag] = useState<number | null>(null);
  const [closing, setClosing] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps a ref in step with this mount's lifetime so a held native reply cannot dismiss a newer sheet
  useLayoutEffect(() => {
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
    if (!mountedRef.current || busyRef.current || anchorTag === null) return;
    busyRef.current = true;
    // Captured once: a tag that is lost mid-flight must not be reused.
    const anchorTagForCall = anchorTag;
    setScanning(true);
    setError(null);
    try {
      const cameraPermission = gt`Allow camera access in Settings, then reopen the scanner.`;
      const result = await scanPairingMutation({
        anchorTag: anchorTagForCall,
        mountToken,
        copy: {
          screenTitle: gt`Pair a Mac`,
          cancel: gt`Cancel`,
          cameraPermission,
          deniedTitle: cameraPermission,
          deniedBody: gt`You can cancel and try again later.`,
          openSettings: gt`Open Settings`,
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
        // Native has saved the Mac even when adding the environment failed.
        props.onSaved();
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
      busyRef.current = false;
      if (mountedRef.current) setScanning(false);
    }
  };

  return (
    <Sheet
      title={gt`Add Mac`}
      onClose={() => {
        if (mountedRef.current) props.onClose();
      }}
      closing={closing}
      dismissDisabled={scanning}
    >
      <ConnectionScrollView
        nestedScrollEnabled
        className="flex-1 bg-sheet-solid"
        contentContainerClassName="gap-5"
        contentContainerStyle={{ padding: 20 }}
      >
        {!scanAvailable || PairingAnchor === null ? null : (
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
              disabled={scanning || closing}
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
                Sign in to AppShare Network on both devices if needed. On your Mac, choose Settings
                → AppShare Network → Pair Device…
              </T>
            </Text>
            <Text className="text-sm leading-5 text-foreground-muted">
              <T>
                Scan the AppShare Network QR code and allow camera access when prompted. Local Wi-Fi
                QR codes and typed codes won’t work here.
              </T>
            </Text>
          </View>
        ) : (
          <Text className="text-sm leading-5 text-foreground-muted">
            {scanAvailable ? (
              <T>The scanner isn't ready. Close this sheet and try again.</T>
            ) : (
              <PairingUnavailable />
            )}
          </Text>
        )}
        {error === null ? null : (
          <Text accessibilityLiveRegion="polite" className="text-sm text-danger-foreground">
            {error}
          </Text>
        )}
        {Platform.OS === "android" ? (
          <Button
            fullWidth
            label={gt`Close`}
            disabled={scanning || closing}
            onPress={() => {
              if (!mountedRef.current || busyRef.current) return;
              busyRef.current = true;
              setClosing(true);
            }}
          />
        ) : null}
      </ConnectionScrollView>
    </Sheet>
  );
}
