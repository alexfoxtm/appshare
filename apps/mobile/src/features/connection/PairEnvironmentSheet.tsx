import { AppShareConnection } from "@t3tools/client-runtime/connection";
import { errorDisplayMessage } from "@t3tools/client-runtime/errors";
import * as Cause from "effect/Cause";
import * as Schema from "effect/Schema";
import { AsyncResult } from "effect/reactivity";
import { T, msg, useGT } from "gt-react-native";
import { useState } from "react";
import { View } from "react-native";

import { AppText as Text, AppTextInput } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { appShareOfferRefusalText, scanPairing } from "../../connection/onboarding";
import { isAppSharePairingAvailable } from "../../connection/runtime";
import { m } from "../../i18n/messages";
import { useAtomCommand } from "../../state/use-atom-command";
import { useRemoteConnections } from "../../state/use-remote-environment-registry";
import { appSharePairingErrorText, assemblePairingUrl, pairingFieldValue } from "./pairing";

/** Pairs this app with an environment from a pairing link, or an address and code. */
export function PairEnvironmentSheet(props: { readonly onClose: () => void }) {
  const gt = useGT();
  const scanAvailable = isAppSharePairingAvailable();
  const { onConnectPress } = useRemoteConnections();
  const scanPairingMutation = useAtomCommand(scanPairing, { reportFailure: false });
  const [address, setAddress] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // A controlled field is written only after the value passed the offer check,
  // so a pasted one-use secret is never retained in React state.
  const changeField = (next: string, set: (value: string) => void): void => {
    const accepted = pairingFieldValue(next);
    if (accepted === null) {
      setError(appShareOfferRefusalText(scanAvailable));
      return;
    }
    set(accepted);
    setError(null);
  };

  const submit = async () => {
    if (busy || scanning) return;
    const assembly = assemblePairingUrl(address, code);
    if (assembly._tag === "empty") return;
    if (assembly._tag === "refused") {
      setError(appShareOfferRefusalText(scanAvailable));
      return;
    }
    setBusy(true);
    setError(null);
    const outcome = await onConnectPress(assembly.url);
    setBusy(false);
    setError(outcome.error);
    if (outcome.ok) props.onClose();
  };

  const scan = async () => {
    if (scanning || busy) return;
    setScanning(true);
    setError(null);
    const result = await scanPairingMutation({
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
    setError(errorDisplayMessage(cause, m) ?? m(msg`Pairing did not finish.`));
  };

  const canSubmit = address.trim().length > 0 && !busy && !scanning;

  return (
    <Sheet title={gt`Add environment`} onClose={props.onClose} dismissDisabled={busy || scanning}>
      <View collapsable={false} className="gap-5 bg-sheet-solid p-5">
        {scanAvailable ? (
          <View collapsable={false} className="gap-2">
            <Button
              disabled={busy || scanning}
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
        ) : null}
        <Text className="text-sm leading-5 text-foreground-muted">
          {scanAvailable ? (
            <T>Or paste a pairing link from the machine you want to reach.</T>
          ) : (
            <T>
              Paste the pairing link from the machine you want to reach, or enter its address and
              the code it shows.
            </T>
          )}
        </Text>
        <View collapsable={false} className="gap-2">
          <Text className="text-sm font-t3-medium text-foreground-muted">
            <T>Address or pairing link</T>
          </Text>
          <AppTextInput
            accessibilityLabel={gt`Address or pairing link`}
            autoCapitalize="none"
            autoCorrect={false}
            keyboardType="url"
            onChangeText={(next) => {
              changeField(next, setAddress);
            }}
            placeholder={gt`machine.example or https://machine.example#token=…`}
            value={address}
          />
        </View>
        <View collapsable={false} className="gap-2">
          <Text className="text-sm font-t3-medium text-foreground-muted">
            <T>Code</T>
          </Text>
          <AppTextInput
            accessibilityLabel={gt`Pairing code`}
            autoCapitalize="characters"
            autoCorrect={false}
            onChangeText={(next) => {
              changeField(next, setCode);
            }}
            placeholder={gt`ABC123`}
            value={code}
          />
        </View>
        {error === null ? null : (
          <Text accessibilityLiveRegion="polite" className="text-sm text-danger-foreground">
            {error}
          </Text>
        )}
        <Button
          disabled={!canSubmit}
          fullWidth
          label={busy ? gt`Connecting` : gt`Connect`}
          loading={busy}
          onPress={() => {
            void submit();
          }}
          tone={scanAvailable ? "secondary" : "primary"}
        />
      </View>
    </Sheet>
  );
}
