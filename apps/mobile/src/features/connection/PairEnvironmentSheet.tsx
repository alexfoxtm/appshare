import { T, useGT } from "gt-react-native";
import { useState } from "react";
import { View } from "react-native";

import { AppText as Text, AppTextInput } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { Sheet } from "../../components/ui/Sheet";
import { useRemoteConnections } from "../../state/use-remote-environment-registry";
import { buildPairingUrl, parsePairingUrl } from "./pairing";

/** Pairs this app with an environment from a pairing link, host and code, or both. */
export function PairEnvironmentSheet(props: { readonly onClose: () => void }) {
  const gt = useGT();
  const { onConnectPress } = useRemoteConnections();
  const [value, setValue] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async () => {
    const { host, code } = parsePairingUrl(value);
    const pairingUrl = buildPairingUrl(host, code);
    if (!pairingUrl || busy) return;
    setBusy(true);
    setError(null);
    const outcome = await onConnectPress(pairingUrl);
    setBusy(false);
    setError(outcome.error);
    if (outcome.ok) props.onClose();
  };

  return (
    <Sheet title={gt`Add environment`} onClose={props.onClose}>
      <View collapsable={false} className="gap-5 bg-sheet-solid p-5">
        <Text className="text-sm leading-5 text-foreground-muted">
          <T>
            Paste the pairing link from the machine you want to reach, or type its address and the
            code it shows.
          </T>
        </Text>
        <AppTextInput
          accessibilityLabel={gt`Pairing link`}
          autoCapitalize="none"
          autoCorrect={false}
          keyboardType="url"
          multiline
          onChangeText={(next) => {
            setValue(next);
            setError(null);
          }}
          placeholder={gt`https://host#token=…`}
          value={value}
        />
        {error === null ? null : (
          <Text accessibilityLiveRegion="polite" className="text-sm text-danger-foreground">
            {error}
          </Text>
        )}
        <Button
          disabled={value.trim().length === 0}
          fullWidth
          label={busy ? gt`Connecting` : gt`Connect`}
          loading={busy}
          onPress={() => {
            void submit();
          }}
          tone="primary"
        />
      </View>
    </Sheet>
  );
}
