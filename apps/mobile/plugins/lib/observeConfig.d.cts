export interface ObserveManifestExtra {
  readonly relay?: { readonly url?: unknown } | null;
  readonly eas?: { readonly projectId?: unknown } | null;
}

export declare function hasValidProjectId(value: unknown): value is string;
export declare function isObserveConfigured(
  extra: ObserveManifestExtra | null | undefined,
): boolean;
