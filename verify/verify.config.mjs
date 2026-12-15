// Offline verification for the quick-material incremental patch.
//
// Runs the real apps/mobile test environment against THIS snapshot tree
// (REPO), never the checkout. Cache, temp files and the module graph stay in
// OUT. Dependencies are the checkout's installed node_modules, reached
// through symlinks inside this directory; nothing is written to the checkout.
import { resolve } from "node:path";

const repo = process.env.REPO;
const out = process.env.OUT;
const root = repo + "/apps/mobile";

export default {
  root,
  cacheDir: out,
  resolve: {
    alias: [
      { find: /^gt-react-native$/, replacement: "gt-react-native/testing" },
      { find: /^@mobile\//, replacement: root + "/src/" },
      { find: "@mirror", replacement: root + "/modules/appshare-mirror/src/index.ts" },
    ],
  },
  server: { fs: { allow: [repo, out] } },
  test: {
    include: [resolve(out, process.env.PROOF_TEST)],
    environment: "jsdom",
    setupFiles: [
      root + "/../../packages/shared/src/testing/providerEnv.ts",
      root + "/../../packages/shared/src/testing/gitEnv.ts",
    ],
    watch: false,
    cache: false,
    hookTimeout: 60_000,
    testTimeout: 60_000,
    experimental: { fsModuleCache: false },
  },
};
