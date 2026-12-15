/**
 * True in development builds. Bundlers replace `__DEV__` at build time, so this stays a direct
 * reference to it; reading it through `globalThis` would miss the replacement.
 */
export function isDevelopmentBuild(): boolean {
  return typeof __DEV__ !== "undefined" && __DEV__;
}
