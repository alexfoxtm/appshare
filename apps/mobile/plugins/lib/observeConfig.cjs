"use strict";

// Observe's native module reads the EAS project ID from the manifest to build its
// dispatch endpoints. Without one it never initializes them, so a relay alone would
// advertise crash reporting that can never send. Shared by the JS runtime and the
// Android autolinking plugin so every platform agrees on when Observe is usable.
const projectIdPattern = /^[\da-f]{8}-[\da-f]{4}-[1-8][\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/i;

/** @param {unknown} value */
function hasValidProjectId(value) {
  return typeof value === "string" && projectIdPattern.test(value);
}

/** @param {unknown} value */
function hasRelayUrl(value) {
  return typeof value === "string" && value.trim() !== "";
}

/**
 * @param {{ relay?: { url?: unknown } | null, eas?: { projectId?: unknown } | null } | null | undefined} extra
 */
function isObserveConfigured(extra) {
  return hasRelayUrl(extra?.relay?.url) && hasValidProjectId(extra?.eas?.projectId);
}

module.exports = { hasValidProjectId, isObserveConfigured };
