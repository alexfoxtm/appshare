/**
 * Pure projection of the mounted mobile app's showcase target.
 *
 * `apps/mobile/app.config.ts` is the source of truth for the variant identity and the
 * Personal Team iOS override, but it is not imported here: importing it assigns the repo
 * env into `process.env` (including credentials) and resolves `APP_VARIANT` at module
 * load. The resolver instead reads the same root `.env`, `.env.local`, then process
 * environment through `loadRepoEnv`, keeps the merged values local, and passes only the
 * two Personal Team settings to the pure projection below.
 */
import { loadRepoEnv } from "./lib/public-config.ts";

export type ShowcaseAppVariant = "development" | "preview" | "production";

/** The showcase harness captures the production variant, like `showcase` in apps/mobile. */
export const SHOWCASE_APP_VARIANT: ShowcaseAppVariant = "production";

interface VariantIdentity {
  readonly scheme: string;
  readonly iosBundleIdentifier: string;
  readonly androidPackage: string;
}

/** Mirrors `VARIANT_CONFIG` in `apps/mobile/app.config.ts`. */
const VARIANT_IDENTITIES: Readonly<Record<ShowcaseAppVariant, VariantIdentity>> = {
  development: {
    scheme: "appshare-dev",
    iosBundleIdentifier: "dev.appshare.ipad.dev",
    androidPackage: "dev.appshare.android.dev",
  },
  preview: {
    scheme: "appshare-preview",
    iosBundleIdentifier: "dev.appshare.ipad.preview",
    androidPackage: "dev.appshare.android.preview",
  },
  production: {
    scheme: "appshare",
    iosBundleIdentifier: "dev.appshare.ipad",
    androidPackage: "dev.appshare.android",
  },
};

export interface ShowcaseAppIdentity extends VariantIdentity {
  readonly variant: ShowcaseAppVariant;
}

// The same reverse-DNS check app.config.ts applies to the Personal Team override.
const IOS_BUNDLE_IDENTIFIER_PATTERN = /^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/;

/** Pure: the variant defaults plus the supported Personal Team override. */
function projectShowcaseAppIdentity(
  variant: ShowcaseAppVariant,
  personalTeam: {
    readonly optIn: string | undefined;
    readonly bundleIdentifier: string | undefined;
  },
): ShowcaseAppIdentity {
  const defaults = VARIANT_IDENTITIES[variant];
  if (personalTeam.optIn !== "1") {
    return { variant, ...defaults };
  }
  const bundleIdentifier = personalTeam.bundleIdentifier?.trim();
  if (!bundleIdentifier || !IOS_BUNDLE_IDENTIFIER_PATTERN.test(bundleIdentifier)) {
    throw new Error(
      "T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID must be a reverse-DNS identifier such as com.example.appshare when T3CODE_IOS_PERSONAL_TEAM=1.",
    );
  }
  return { variant, ...defaults, iosBundleIdentifier: bundleIdentifier };
}

/**
 * Resolves the launcher identity with the same repository/environment precedence as
 * `apps/mobile/app.config.ts`: root `.env`, then `.env.local`, then `baseEnv`. The merged
 * environment is read once and discarded; only identity fields leave this module.
 *
 * `repoRoot` is injectable so tests can use synthetic env files instead of the real ones.
 */
export function resolveShowcaseAppIdentity(
  variant: ShowcaseAppVariant,
  {
    baseEnv,
    repoRoot,
  }: {
    readonly baseEnv: Readonly<Record<string, string | undefined>>;
    readonly repoRoot?: string;
  },
): ShowcaseAppIdentity {
  const repoEnv = loadRepoEnv({ baseEnv, ...(repoRoot ? { repoRoot } : {}) });
  return projectShowcaseAppIdentity(variant, {
    optIn: repoEnv.T3CODE_IOS_PERSONAL_TEAM,
    bundleIdentifier: repoEnv.T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID,
  });
}

/**
 * Scenes the mounted app can render and acknowledge.
 *
 * The native controls expose `getShowcaseScene` and `markShowcaseReady`, but no mounted
 * route consumes them: the navigator registers Connections, Mirror and settings screens
 * only. Every configured scene stays unsupported until a local AppShare fixture scene
 * with a render acknowledgement exists.
 */
export const SHOWCASE_SUPPORTED_SCENES: ReadonlyArray<string> = [];

export function unsupportedShowcaseScenes(
  scenes: ReadonlyArray<string>,
  supported: ReadonlyArray<string> = SHOWCASE_SUPPORTED_SCENES,
): ReadonlyArray<string> {
  const supportedScenes = new Set(supported);
  return [...new Set(scenes.filter((scene) => !supportedScenes.has(scene)))];
}

/**
 * Refuses legacy showcase scenes before any build, Metro, pairing, device or cleanup
 * side effect: a capture cannot succeed without a mounted scene receiver.
 */
export function assertShowcaseScenesSupported(
  captures: ReadonlyArray<{ readonly scenes: ReadonlyArray<string> }>,
): void {
  const unsupported = unsupportedShowcaseScenes(captures.flatMap((capture) => capture.scenes));
  if (unsupported.length === 0) return;
  throw new Error(
    `The mounted app has no showcase scene receiver for: ${unsupported.join(", ")}. ` +
      "Add a local AppShare fixture scene with a render acknowledgement before capturing; nothing was built, launched, paired or cleaned up.",
  );
}
