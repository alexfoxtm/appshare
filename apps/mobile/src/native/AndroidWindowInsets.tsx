import type { ReactNode } from "react";

/** One inset source's edges in dp, each side kept on its own. */
export type NativeWindowEdgeInsets = {
  readonly top: number;
  readonly right: number;
  readonly bottom: number;
  readonly left: number;
};

/**
 * The window's inset sources as Android reports them, never merged: the system
 * bars, the display cutout and the IME each carry their own four edges.
 */
export type NativeWindowInsets = {
  readonly systemBars: NativeWindowEdgeInsets;
  readonly displayCutout: NativeWindowEdgeInsets;
  readonly ime: NativeWindowEdgeInsets;
  readonly imeVisible: boolean;
};

export type AndroidWindowInsetsReport = {
  readonly insets: NativeWindowInsets | null;
  /** The native observer to render in the screen; null off Android. */
  readonly observer: ReactNode;
};

/**
 * Splits the window's insets into their sources. Only Android reports them
 * apart; elsewhere the safe-area hook's merged value is all there is, so no
 * observer is drawn and the caller falls back to it.
 */
export function useAndroidWindowInsets(): AndroidWindowInsetsReport {
  return NO_WINDOW_INSETS;
}

const NO_WINDOW_INSETS: AndroidWindowInsetsReport = { insets: null, observer: null };
