import { useNavigation, useRoute } from "@react-navigation/native";
import { use, type ComponentProps } from "react";
import { Platform, useWindowDimensions } from "react-native";

import { ListRow } from "../../../components/ui/ListRow";
import { ListRowLayout } from "../../../components/ui/ListRowLayout";
import { RowPressable } from "../../../components/ui/RowPressable";
import { cn } from "../../../lib/cn";
import type { SettingsPageTarget } from "./settings-page-targets";
import { SettingsSidebarContext } from "./SettingsSection";
import { openSettings } from "../settings-navigation";

export function SettingsRow(props: {
  readonly disabled?: boolean;
  readonly icon: ComponentProps<typeof ListRow>["icon"];
  readonly interactionClassName?: string;
  readonly label: string;
  readonly value?: string;
  /** Whether a value wraps under the label or stays one truncated line. */
  readonly valueLayout?: "wrap" | "truncate";
  readonly target?: SettingsPageTarget;
  readonly onPress?: () => void;
  /** `onDark` keeps the row readable inside the always-dark Mirror chrome. */
  readonly tone?: "default" | "onDark";
  readonly accessibilityHint?: string;
}) {
  const navigation = useNavigation();
  const { fontScale } = useWindowDimensions();
  const sidebar = use(SettingsSidebarContext);
  // The Settings list opens pages in place of the detail column; a page's own rows push below.
  const routeName = useRoute().name;
  const inList = ["Home", "Settings"].includes(routeName);
  const valueLayout = props.valueLayout ?? (Platform.OS === "android" ? "wrap" : "truncate");
  const content = {
    icon: fontScale >= 2 ? undefined : props.icon,
    label: props.label,
    description: valueLayout === "wrap" ? props.value : undefined,
    detail: valueLayout === "truncate" ? props.value : undefined,
    disabled: props.disabled,
  };
  const onPress = () => {
    if (props.target) {
      if (routeName === "SettingsAppearance" && !navigation.isFocused()) return;
      if (inList) openSettings(navigation, props.target);
      else navigation.navigate(props.target);
    } else {
      props.onPress?.();
    }
  };
  if (sidebar) {
    const selected = props.target !== undefined && props.target === sidebar.selected;
    return (
      <RowPressable
        accessibilityRole="button"
        accessibilityLabel={[props.label, props.value].filter(Boolean).join(", ")}
        accessibilityState={{ disabled: Boolean(props.disabled), selected }}
        disabled={props.disabled}
        onPress={onPress}
        className={cn(
          "rounded-2xl",
          props.tone === "onDark" && "bg-[#2C2C2E]",
          selected && "bg-thread-selected",
        )}
      >
        <ListRowLayout {...content} tone={props.tone} />
      </RowPressable>
    );
  }
  return (
    <ListRow
      {...content}
      onPress={onPress}
      interactionClassName={props.interactionClassName}
      tone={props.tone}
      accessibilityHint={props.accessibilityHint}
    />
  );
}
