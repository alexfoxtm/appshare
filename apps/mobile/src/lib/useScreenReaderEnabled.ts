import { useEffect, useState } from "react";
import { AccessibilityInfo } from "react-native";

/** The system screen reader's current state; null until the first answer. */
export function useScreenReaderEnabled(): boolean | null {
  const [enabled, setEnabled] = useState<boolean | null>(null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- reads the system screen reader state and follows its change event
  useEffect(() => {
    let alive = true;
    void AccessibilityInfo.isScreenReaderEnabled().then(
      (value) => {
        if (alive) setEnabled((current) => current ?? value);
      },
      () => {
        if (alive) setEnabled((current) => current ?? false);
      },
    );
    const subscription = AccessibilityInfo.addEventListener("screenReaderChanged", setEnabled);
    return () => {
      alive = false;
      subscription.remove();
    };
  }, []);
  return enabled;
}
