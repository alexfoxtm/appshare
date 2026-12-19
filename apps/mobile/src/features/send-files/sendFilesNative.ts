import { requireOptionalNativeModule } from "expo";
import * as Schema from "effect/Schema";

import type { HomeFilesEvent, SendFilesNativeModule } from "./sendFilesContract";

const MODULE_NAME = "AppShareMirror";

export class SendFilesNativeUnavailableError extends Schema.TaggedError<SendFilesNativeUnavailableError>()(
  "SendFilesNativeUnavailableError",
  { method: Schema.String },
) {
  override get message(): string {
    return `AppShare does not offer ${this.method} in this build.`;
  }
}

// Only a found module is kept: a miss is checked again on the next call, so a
// build that links the module later is seen without a reload.
let foundModule: SendFilesNativeModule | null = null;

function nativeModule(): SendFilesNativeModule | null {
  if (foundModule) return foundModule;
  const module = requireOptionalNativeModule<SendFilesNativeModule>(MODULE_NAME);
  if (module) foundModule = module;
  return module ?? null;
}

function unavailable(method: string): never {
  throw new SendFilesNativeUnavailableError({ method });
}

export function isSendFilesAvailable(): boolean {
  const module = nativeModule();
  return (
    typeof module?.openHomeFiles === "function" &&
    typeof module?.pickHomeFiles === "function" &&
    typeof module?.removeHomeFile === "function" &&
    typeof module?.sendHomeFiles === "function" &&
    typeof module?.stopHomeFiles === "function" &&
    typeof module?.closeHomeFiles === "function" &&
    typeof module?.addListener === "function"
  );
}

export function openHomeFiles(owner: number, macId: string, revision: string): void {
  const module = nativeModule();
  if (!module || typeof module.openHomeFiles !== "function") unavailable("openHomeFiles");
  module.openHomeFiles(owner, macId, revision);
}

export function pickHomeFiles(
  owner: number,
  source: "photos" | "files",
): Promise<{ added: number; refused: number }> {
  const module = nativeModule();
  if (!module || typeof module.pickHomeFiles !== "function") {
    return Promise.reject(new SendFilesNativeUnavailableError({ method: "pickHomeFiles" }));
  }
  return module.pickHomeFiles(owner, source);
}

export function removeHomeFile(owner: number, id: string): void {
  const module = nativeModule();
  if (!module || typeof module.removeHomeFile !== "function") unavailable("removeHomeFile");
  module.removeHomeFile(owner, id);
}

/**
 * Android only: the files of one drop become rows of this run, and their ids
 * come back so the screen can send them. A build without the call, a run that
 * is not open, or a drop another one replaced answers nothing.
 */
export function adoptHomeFileDrop(owner: number, token: string): Promise<string[]> {
  const module = nativeModule();
  if (!module || typeof module.adoptHomeFileDrop !== "function") return Promise.resolve([]);
  return module.adoptHomeFileDrop(owner, token);
}

/** Android only: closes a staged drop that no send run will adopt. */
export function discardHomeFileDrop(token: string): void {
  const module = nativeModule();
  if (!module || typeof module.discardHomeFileDrop !== "function") return;
  module.discardHomeFileDrop(token);
}

export function sendHomeFiles(owner: number, ids: string[]): void {
  const module = nativeModule();
  if (!module || typeof module.sendHomeFiles !== "function") unavailable("sendHomeFiles");
  module.sendHomeFiles(owner, ids);
}

export function stopHomeFiles(owner: number): void {
  const module = nativeModule();
  if (!module || typeof module.stopHomeFiles !== "function") unavailable("stopHomeFiles");
  module.stopHomeFiles(owner);
}

export function closeHomeFiles(owner: number): void {
  const module = nativeModule();
  if (!module || typeof module.closeHomeFiles !== "function") unavailable("closeHomeFiles");
  module.closeHomeFiles(owner);
}

/** Subscribes to the full snapshots; a build without the event listens to nothing. */
export function subscribeHomeFiles(listener: (event: HomeFilesEvent) => void): () => void {
  const module = nativeModule();
  if (typeof module?.addListener !== "function") return () => {};
  const subscription = module.addListener("homeFiles", listener);
  return () => subscription.remove();
}
