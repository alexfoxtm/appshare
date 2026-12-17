import type { NavigationProp } from "@react-navigation/native";
import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import type { ReactNode } from "react";
import { View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import type { RootStackParamList } from "../../Stack";
import { Button } from "../../components/ui/Button";

/**
 * The Send files screen plus its way into the device files browser. Send files
 * owns its run, so the browser opens beside it instead of replacing it.
 */
export function SendFilesFilesLayout({ children }: { readonly children: ReactNode }) {
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const insets = useSafeAreaInsets();
  const gt = useGT();
  return (
    <View className="flex-1">
      {children}
      <View
        pointerEvents="box-none"
        style={{ position: "absolute", right: insets.right + 16, bottom: insets.bottom + 16 }}
      >
        <Button
          label={gt`Device files`}
          icon="folder"
          size="compact"
          tone="secondary"
          onPress={() => navigation.navigate("Files")}
        />
      </View>
    </View>
  );
}
