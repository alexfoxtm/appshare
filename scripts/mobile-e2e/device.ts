// @effect-diagnostics nodeBuiltinImport:off globalTimers:off globalDate:off - Host-side device automation uses Node subprocess and timing APIs directly.

import * as NodeChildProcess from "node:child_process";
import * as NodeFSP from "node:fs/promises";
import * as NodePath from "node:path";
import * as NodeProcess from "node:process";
import * as Schema from "effect/Schema";
import { PNG } from "pngjs";

import { findTarget, type Snapshot, type SnapshotNode } from "./checks.ts";
import type { Pose } from "./poses.ts";

export const DEV_IOS_ID = "dev.appshare.ipad.dev";
export const DEV_ANDROID_ID = "dev.appshare.android.dev";

export interface RunResult {
  readonly code: number;
  readonly stdout: string;
  readonly stderr: string;
}

export function run(
  command: string,
  args: ReadonlyArray<string>,
  options: {
    readonly cwd?: string;
    readonly env?: NodeJS.ProcessEnv;
    readonly allowFailure?: boolean;
    readonly timeoutMs?: number;
  } = {},
): Promise<RunResult> {
  return new Promise((resolve, reject) => {
    const child = NodeChildProcess.spawn(command, args, {
      ...(options.cwd ? { cwd: options.cwd } : {}),
      env: options.env ?? NodeProcess.env,
      stdio: ["ignore", "pipe", "pipe"],
      ...(options.timeoutMs ? { timeout: options.timeoutMs } : {}),
    });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (chunk) => (stdout += chunk));
    child.stderr.on("data", (chunk) => (stderr += chunk));
    child.on("error", reject);
    child.on("close", (code) => {
      if (code !== 0 && !options.allowFailure)
        reject(new Error(`${command} ${args.join(" ")} failed (${code}): ${stderr || stdout}`));
      else resolve({ code: code ?? 1, stdout, stderr });
    });
  });
}

export const delay = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** How this run reaches the pool: one agent-device config, from one workspace. */
export interface Pool {
  readonly repoRoot: string;
  readonly agentDevice: string;
  /** The gateway's agent-device front, `<gateway>/v1/agent-device`. */
  readonly agentDeviceUrl: string;
  /**
   * agent-device ties a lease to the workspace it was opened from and reads it from both the
   * real cwd and $PWD, so every command runs from this real path with a matching PWD.
   */
  readonly workspace: string;
  readonly env: NodeJS.ProcessEnv;
}

class AgentDeviceError extends Schema.TaggedError<AgentDeviceError>()("AgentDeviceError", {
  message: Schema.String,
}) {}

const isAgentDeviceError = Schema.is(AgentDeviceError);

// A shared pool's workers drop off the gateway and stall under load for seconds at a time.
const TRANSIENT =
  /Remote daemon is unavailable|not connected to the gateway|still finishing a previous command|Invalid daemon response|Daemon request timed out|no worker connected/i;

/** Failures that say the pool could not serve the pose, not that the app misbehaved. */
export const poolError = (message: string) =>
  TRANSIENT.test(message) ||
  /Daemon connection closed|Failed to read daemon response|WORKER_UNREACHABLE|xcrun timed out|refused by simlock|is not available on this simlock/i.test(
    message,
  );

export interface Frame {
  readonly width: number;
  readonly height: number;
  /** No sampled pixel is brighter than the floor, so the frame shows nothing. */
  readonly black: boolean;
}

/** Reads a PNG's size and whether it is an empty black frame. */
export function readFrame(bytes: Uint8Array): Frame {
  const png = PNG.sync.read(Buffer.from(bytes));
  let black = true;
  for (let offset = 0; offset < png.data.length && black; offset += 4 * 997) {
    black =
      (png.data[offset] ?? 0) <= 8 &&
      (png.data[offset + 1] ?? 0) <= 8 &&
      (png.data[offset + 2] ?? 0) <= 8;
  }
  return { width: png.width, height: png.height, black };
}

/**
 * Whether two sizes have the same shape. The Duo's cover (466×678, 0.687) and inner window
 * (669×951, 0.703) differ by 0.016, so the threshold must stay under that to reject the wrong
 * panel; a pixel of rounding at any density stays far below 0.005.
 */
export const sameShape = (
  a: { readonly width: number; readonly height: number },
  b: { readonly width: number; readonly height: number },
) => Math.abs(a.width / a.height - b.width / b.height) < 0.005;

/** The agent-device arguments for one screenshot, with only the flags the device accepts. */
export function captureArgs(
  path: string,
  options: {
    readonly platform: Pose["platform"];
    /** Pixel density is simulator-only; a physical device rejects it. */
    readonly physical?: boolean;
    readonly density?: boolean;
    readonly runner?: boolean;
  },
): string[] {
  return [
    "screenshot",
    path,
    // iOS defaults to 1x points, too coarse for anyone reviewing the screenshot.
    ...(options.platform === "ios" &&
    !options.physical &&
    !options.runner &&
    options.density !== false
      ? ["--pixel-density", "2"]
      : []),
    ...(options.runner ? ["--capture-backend", "runner"] : []),
  ];
}

/**
 * Whether an `open` result leased a physical device. `open --json` flattens the session:
 * `device` is its name string and `kind` is "simulator", "emulator" or "device".
 */
export const isPhysicalDevice = (opened: Record<string, unknown>) => opened.kind === "device";

/** Presses `selector`, and when that press is refused presses the centre of `node`'s rect. */
export async function pressWithFallback(
  press: (args: ReadonlyArray<string>) => Promise<unknown>,
  selector: string,
  node: SnapshotNode | undefined,
): Promise<"selector" | "rect"> {
  try {
    await press(["press", selector]);
    return "selector";
  } catch (error) {
    if (!node?.rect) throw error;
    await press([
      "press",
      String(Math.round(node.rect.x + node.rect.width / 2)),
      String(Math.round(node.rect.y + node.rect.height / 2)),
    ]);
    return "rect";
  }
}

export class Device {
  readonly pose: Pose;

  /** The app id the pose runs: the iOS bundle id or the Android package. */
  get appId(): string {
    return this.pose.platform === "android" ? DEV_ANDROID_ID : DEV_IOS_ID;
  }

  readonly session: string;
  readonly pool: Pool;
  /** A physical device rejects simulator-only capture flags such as pixel density. */
  private physical = false;

  private constructor(pose: Pose, session: string, pool: Pool) {
    this.pose = pose;
    this.session = session;
    this.pool = pool;
  }

  /** Leases a device for the pose; `open` waits in the pool's queue while every match is busy. */
  static async lease(pose: Pose, pool: Pool, runId: string): Promise<Device> {
    const device = new Device(pose, `t3-e2e-${runId}-${pose.id}`, pool);
    await device.agent(["connect", "proxy", "--daemon-base-url", pool.agentDeviceUrl]);
    const opened = await device.agent(
      [
        "open",
        "--platform",
        pose.platform,
        "--device",
        pose.device,
        // A real keyboard, so the layout under it is what people see.
        ...(pose.platform === "android" ? ["--no-test-ime"] : []),
      ],
      { timeoutMs: 420_000 },
    );
    device.physical = isPhysicalDevice(opened);
    return device;
  }

  async agent(
    args: ReadonlyArray<string>,
    options: { readonly timeoutMs?: number } = {},
  ): Promise<Record<string, unknown>> {
    for (let attempt = 1; ; attempt++) {
      try {
        return await this.agentOnce(args, options);
      } catch (error) {
        if (attempt >= 5 || !isAgentDeviceError(error) || !TRANSIENT.test(error.message))
          throw error;
        await delay(5_000 * attempt);
      }
    }
  }

  private async agentOnce(
    args: ReadonlyArray<string>,
    options: { readonly timeoutMs?: number },
  ): Promise<Record<string, unknown>> {
    const { stdout, stderr } = await run(
      NodeProcess.execPath,
      [this.pool.agentDevice, ...args, "--session", this.session, "--json"],
      {
        cwd: this.pool.workspace,
        env: this.pool.env,
        allowFailure: true,
        timeoutMs: options.timeoutMs ?? 120_000,
      },
    );
    let parsed: { success: boolean; data?: Record<string, unknown>; error?: { message: string } };
    try {
      parsed = JSON.parse(stdout);
    } catch {
      throw new AgentDeviceError({
        message: `agent-device ${args[0]}: ${(stderr || stdout).slice(-400)}`,
      });
    }
    if (!parsed.success)
      throw new AgentDeviceError({
        message: `agent-device ${args.join(" ")}: ${parsed.error?.message}`,
      });
    return parsed.data ?? {};
  }

  /** The shared-cache dev client for a checkout (this one by default); the worker downloads it itself. */
  async install(checkout = this.pool.repoRoot) {
    await run(
      NodeProcess.execPath,
      [
        NodePath.join(checkout, "scripts/mobile-native-client.ts"),
        "ensure",
        this.pose.platform,
        "--session",
        this.session,
      ],
      { cwd: this.pool.workspace, env: this.pool.env, timeoutMs: 600_000 },
    );
  }

  /** Device settings that must be in place before the app starts. */
  async prepare() {
    await this.agent(["settings", "appearance", this.pose.appearance]);
    if (this.pose.textSize) await this.agent(["settings", "text-size", this.pose.textSize]);
    if (this.pose.fold) await this.agent(["fold", this.pose.fold]);
  }

  async launch(metroUrl: string) {
    const url = encodeURIComponent(metroUrl);
    await this.agent(
      [
        "open",
        this.appId,
        `appshare-dev://expo-development-client/?url=${url}&disableOnboarding=1&disableFab=1&disableAutoLaunch=1`,
        // A real keyboard, so the layout under it is what people see.
        ...(this.pose.platform === "android" ? ["--no-test-ime"] : []),
      ],
      { timeoutMs: 180_000 },
    );
    await this.acceptOpenPrompt();
  }

  /**
   * agent-device names rotations relative to the device's natural orientation, which is
   * landscape on tablets and unfolded folds, so try each name until the screen has the shape.
   */
  async orient(shape: "landscape" | "portrait"): Promise<Snapshot> {
    let snapshot = await this.snapshot();
    for (const name of ["landscape-left", "portrait", "landscape-right"]) {
      const { width, height } = snapshot.viewport;
      if (width > height === (shape === "landscape")) return snapshot;
      await this.agent(["orientation", name]);
      await delay(2_000);
      snapshot = await this.snapshot();
    }
    return snapshot;
  }

  async openUrl(url: string) {
    await this.agent(["open", this.appId, url]);
    await this.acceptOpenPrompt();
  }

  /** iOS asks before another app opens a custom scheme, and agent-device does not always answer. */
  private async acceptOpenPrompt() {
    if (this.pose.platform !== "ios") return;
    await delay(1_500);
    const accepted = await this.agent(["alert", "accept"]).then(
      () => true,
      () => false,
    );
    if (accepted) return;
    // On the Duo the prompt is invisible to `alert accept`. Its Open button sits just right
    // of and below the screen's centre; only a foldable gets that blind tap, where the
    // prompt is expected, so an absent prompt cannot turn into a stray tap elsewhere.
    if (this.pose.fold === undefined) return;
    const viewport = await this.snapshot().then(
      (snapshot) => snapshot.viewport,
      () => null,
    );
    if (viewport)
      await this.pressAt(viewport.width / 2 + 76, viewport.height / 2 + 8).catch(() => undefined);
  }

  async snapshot(): Promise<Snapshot> {
    return (await this.agent(["snapshot"])) as unknown as Snapshot;
  }

  async waitFor(predicate: (snapshot: Snapshot) => boolean, label: string, timeoutMs = 60_000) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const snapshot = await this.snapshot().catch(() => null);
      if (snapshot && predicate(snapshot)) return snapshot;
      await delay(750);
    }
    throw new Error(`timed out waiting for ${label}`);
  }

  private async capture(
    path: string,
    options: { readonly density?: boolean; readonly runner?: boolean } = {},
  ) {
    await this.agent(
      captureArgs(path, {
        platform: this.pose.platform,
        physical: this.physical,
        ...options,
      }),
    );
  }

  /**
   * Captures the active app screen. On a real Duo agent-device treats the switched-off
   * cover display as primary and saves a black frame; the snapshot's viewport is the
   * active window, so a black capture of a different shape is the wrong panel. Retry
   * once, then ask the runner, which captures the app window instead of the primary
   * display, and fail loudly rather than keep a black frame as evidence.
   */
  async screenshot(path: string) {
    await this.capture(path);
    let rejected = readFrame(await NodeFSP.readFile(path));
    if (!rejected.black) return;
    const viewport = await this.snapshot().then(
      (snapshot) => snapshot.viewport,
      () => null,
    );
    // A screen that really is black has the active window's shape; keep it.
    if (!viewport || sameShape(rejected, viewport)) return;
    await delay(1_000);
    await this.capture(path);
    rejected = readFrame(await NodeFSP.readFile(path));
    if (!rejected.black || sameShape(rejected, viewport)) return;
    // Only read the runner's frame when its capture actually succeeded; a failed capture
    // leaves the previous frame on disk, which must not be reported as the runner's.
    const runner = await this.capture(path, { runner: true }).then(
      async () => readFrame(await NodeFSP.readFile(path)),
      () => null,
    );
    if (runner) {
      if (!runner.black || sameShape(runner, viewport)) return;
      rejected = runner;
    }
    throw new AgentDeviceError({
      message: `screenshot ${path} is an all-black ${rejected.width}×${rejected.height} frame while the app window is ${viewport.width}×${viewport.height}: on the iPhone Duo the switched-off cover display is primary. Capture the active display instead (docs/operations/00_development.md#iphone-duo).`,
    });
  }

  /** Presses a ref or selector, falling back to the centre of the target's snapshot rect. */
  async tap(target: string | SnapshotNode) {
    const selector = typeof target === "string" ? target : target.ref ? `@${target.ref}` : null;
    if (selector) {
      // Resolve before pressing: refs belong to the latest snapshot, and a refused press
      // must still have a rect to fall back on.
      const node =
        typeof target === "string"
          ? await this.snapshot().then(
              (snapshot) => findTarget(snapshot, target),
              () => undefined,
            )
          : target;
      await pressWithFallback((args) => this.agent(args), selector, node);
      return;
    }
    if (typeof target === "string")
      throw new AgentDeviceError({ message: `cannot tap ${target} without a snapshot rect` });
    await this.pressCenter(target);
  }

  private async pressCenter(node: SnapshotNode) {
    if (!node.rect)
      throw new AgentDeviceError({ message: `no rect for ${node.label ?? node.ref ?? "target"}` });
    await this.pressAt(node.rect.x + node.rect.width / 2, node.rect.y + node.rect.height / 2);
  }

  private async pressAt(x: number, y: number) {
    await this.agent(["press", String(Math.round(x)), String(Math.round(y))]);
  }

  /** Runs an action while recording, so transitions can be checked frame by frame. */
  async recorded(directory: string, name: string, action: () => Promise<unknown>) {
    const video = NodePath.join(directory, `${name}.mp4`);
    await this.agent(["record", "start", video, "--hide-touches"]);
    try {
      await action();
      await delay(2_000);
    } finally {
      await this.agent(["record", "stop"], { timeoutMs: 180_000 }).catch(() => undefined);
    }
    return video;
  }

  async release() {
    await this.agent(["close"]).catch(() => undefined);
  }
}
