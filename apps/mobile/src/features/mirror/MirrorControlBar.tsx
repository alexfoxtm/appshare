import { useGT } from "gt-react-native";
import { useLayoutEffect, useRef, useState } from "react";
import { Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { cn } from "../../lib/cn";
import { newCapsuleHoldOwner, type ChromeHoldOwner } from "./mirrorChromePolicy";
import type { MirrorControlSnapshot } from "./useMirrorSession";

export function MirrorControlBar(props: {
  readonly control: MirrorControlSnapshot;
  readonly visible: () => boolean;
  readonly onNotice?: ((message: string) => void) | undefined;
  readonly chrome?: {
    readonly hold: (key: "focus", on: boolean, owner?: ChromeHoldOwner) => void;
  };
}) {
  const gt = useGT();
  const { control } = props;
  const [owner] = useState(newCapsuleHoldOwner);
  const mounted = useRef(false);
  const held = useRef(false);
  const chrome = useRef(props.chrome);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keep the current chrome setter for native focus loss
  useLayoutEffect(() => {
    chrome.current = props.chrome;
  }, [props.chrome]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a removed native focus target may never blur
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      if (held.current) chrome.current?.hold("focus", false, owner);
      held.current = false;
    };
  }, [owner]);

  if (control.phase !== "active") return null;
  return (
    <View pointerEvents="box-none" className="items-center">
      <Pressable
        accessibilityRole="switch"
        accessibilityLabel={gt`Keyboard`}
        accessibilityState={{
          checked: control.keyboardVisible,
          disabled: !control.canToggleKeyboard,
        }}
        disabled={!control.canToggleKeyboard}
        onPress={() => {
          if (!mounted.current || !props.visible() || !control.canToggleKeyboard) return;
          void control.toggleKeyboard().then((message) => {
            if (message && mounted.current && props.visible()) props.onNotice?.(message);
          });
        }}
        onFocus={() => {
          if (!mounted.current || !props.visible()) return;
          held.current = true;
          chrome.current?.hold("focus", true, owner);
        }}
        onBlur={() => {
          if (!held.current) return;
          held.current = false;
          chrome.current?.hold("focus", false, owner);
        }}
        className={cn(
          "min-h-[44px] min-w-[44px] max-w-full flex-row items-center justify-center gap-1.5 rounded-full border border-secondary-border px-4 py-2 android:min-h-[48px] android:min-w-[48px]",
          control.keyboardVisible ? "bg-primary" : "bg-secondary",
          control.canToggleKeyboard ? "active:opacity-70" : "opacity-60",
        )}
      >
        <SymbolView
          name={
            control.keyboardVisible
              ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
              : { ios: "keyboard", android: "keyboard" }
          }
          size={18}
          tintColorClassName={
            control.keyboardVisible ? "accent-primary-foreground" : "accent-secondary-foreground"
          }
        />
        <AppText
          className={cn(
            "shrink text-sm font-t3-medium",
            control.keyboardVisible ? "text-primary-foreground" : "text-secondary-foreground",
          )}
        >
          {gt`Keyboard`}
        </AppText>
      </Pressable>
    </View>
  );
}
