import type { ExpoConfig } from "expo/config";

export declare const FOLD_CONFIG_CHANGES: readonly string[];

export declare function withFoldConfigChanges(existing: string | null | undefined): string;

export default function withAndroidFoldConfigChanges(config: ExpoConfig): ExpoConfig;
