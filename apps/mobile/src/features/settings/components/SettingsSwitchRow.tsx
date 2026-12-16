import type { ComponentProps } from "react";
import { useWindowDimensions } from "react-native";

import { ListToggleRow } from "../../../components/ui/ListToggleRow";

export function SettingsSwitchRow({
  subtitle,
  ...props
}: Omit<ComponentProps<typeof ListToggleRow>, "description"> & {
  readonly subtitle?: string;
}) {
  const { fontScale } = useWindowDimensions();
  // At 2x the words need the icon column more than the decoration does.
  return (
    <ListToggleRow
      {...props}
      icon={fontScale >= 2 ? undefined : props.icon}
      description={subtitle}
    />
  );
}
