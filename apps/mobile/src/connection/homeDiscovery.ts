import { requireOptionalNativeModule } from "expo";
import { Platform } from "react-native";

export type HomeDiscoverySnapshot = {
  readonly phase: "searching" | "ready" | "policyDenied" | "unavailable" | "failed";
  readonly names: readonly string[];
  readonly unnamedCount: number;
};

interface HomeDiscoveryModule {
  startHomeDiscovery(): string;
  stopHomeDiscovery(token: string): void;
  addListener(
    name: "onHomeDiscovery",
    listener: (event: HomeDiscoverySnapshot & { readonly token: string }) => void,
  ): { remove(): void };
}

export function observeHomeDiscovery(
  listener: (snapshot: HomeDiscoverySnapshot) => void,
): () => void {
  let native: HomeDiscoveryModule | null = null;
  let subscription: { remove(): void } | undefined;
  let token = "";
  let disposed = false;
  const dispose = () => {
    if (disposed) return;
    disposed = true;
    try {
      subscription?.remove();
    } catch {
      // The Expo context may already be gone. Still release the native owner.
    }
    try {
      if (token) native?.stopHomeDiscovery(token);
    } catch {
      // Native teardown also retires all outstanding observations.
    }
  };

  try {
    if (Platform.OS === "ios") {
      native = requireOptionalNativeModule<HomeDiscoveryModule>("AppShareNetwork");
    }
    if (
      typeof native?.startHomeDiscovery === "function" &&
      typeof native.stopHomeDiscovery === "function" &&
      typeof native.addListener === "function"
    ) {
      subscription = native.addListener("onHomeDiscovery", (event) => {
        if (disposed || !token || event?.token !== token) return;
        const { phase, names, unnamedCount } = event;
        listener({ phase, names, unnamedCount });
      });
      token = native.startHomeDiscovery();
      if (token) return dispose;
    }
  } catch {
    // A missing or partial native module cannot report a permission decision.
  }
  dispose();
  listener({ phase: "unavailable", names: [], unnamedCount: 0 });
  return dispose;
}
