const fs = require("node:fs");
const path = require("node:path");

const { withDangerousMod } = require("expo/config-plugins");

// Exact audited pod versions (see the iPhone Podfile.lock receipt at
// orca/tmp/appshare-mobile-070/iphone-podlock). They live here, in tracked
// source, so a clean prebuild regenerates them instead of losing them with
// the ignored ios/ directory. Keep this list equal to the lock's pin set.
const PINS = [
  ["GoogleUtilities", "8.1.5"],
  ["RecaptchaInterop", "101.0.0"],
  ["ReachabilitySwift", "5.2.4"],
];
const MARKER = "# t3code: exact audited pod pins (iphone-podlock receipt)";

module.exports = function withPinnedIosPods(config) {
  return withDangerousMod(config, [
    "ios",
    async (cfg) => {
      const podfile = path.join(cfg.modRequest.platformProjectRoot, "Podfile");
      const source = fs.readFileSync(podfile, "utf8");
      if (source.includes(MARKER)) return cfg;
      const anchor = "  use_expo_modules!\n";
      if (!source.includes(anchor)) {
        throw new Error("Podfile has no use_expo_modules! anchor to pin pods after");
      }
      const pins = PINS.map(([name, version]) => `  pod '${name}', '${version}'`).join("\n");
      fs.writeFileSync(podfile, source.replace(anchor, `${anchor}  ${MARKER}\n${pins}\n`));
      return cfg;
    },
  ]);
};
