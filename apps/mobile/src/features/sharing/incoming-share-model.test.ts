import { describe, expect, it } from "vite-plus/test";

import { isOwnedShareFileUri, isShareFileUriUnderOwnedRoots } from "./incoming-share-model";

const uuid = "123e4567-e89b-12d3-a456-426614174000";

describe("isShareFileUriUnderOwnedRoots", () => {
  it.each([
    [
      "matches iOS /private/var with /var",
      "file:///private/var/mobile/Containers/Shared/AppShare/file.bin",
      ["file:///var/mobile/Containers/Shared/AppShare"],
      true,
    ],
    [
      "contains children of a root without a trailing slash",
      "file:///var/mobile/Containers/Shared/AppShare/file.bin",
      ["file:///var/mobile/Containers/Shared/AppShare"],
      true,
    ],
    [
      "does not treat the root itself as a child",
      "file:///var/mobile/Containers/Shared/AppShare",
      ["file:///var/mobile/Containers/Shared/AppShare"],
      false,
    ],
    [
      "rejects a non-file scheme",
      "https:///var/mobile/Containers/Shared/AppShare/file.bin",
      ["file:///var/mobile/Containers/Shared/AppShare"],
      false,
    ],
    [
      "rejects a decoded parent segment",
      "file:///var/mobile/Containers/Shared/AppShare/%2e%2e/file.bin",
      ["file:///var/mobile/Containers/Shared/AppShare"],
      false,
    ],
    ["rejects an unparsable URI", "not a URI", ["file:///var"], false],
    [
      "owns a file under any supplied root",
      "file:///var/mobile/Containers/Shared/AppShare/file.bin",
      ["file:///var/mobile/Containers/Data", "file:///var/mobile/Containers/Shared/AppShare"],
      true,
    ],
    [
      "does not own a file outside every root",
      "file:///var/mobile/Containers/Shared/Other/file.bin",
      ["file:///var/mobile/Containers/Shared/AppShare"],
      false,
    ],
    ["owns nothing when the root list is empty", "file:///var/mobile/file.bin", [], false],
  ] as const)("%s", (_name, uri, ownedRootUris, expected) => {
    expect(isShareFileUriUnderOwnedRoots(uri, ownedRootUris)).toBe(expected);
  });
});

describe("isOwnedShareFileUri", () => {
  const owned = {
    platform: "ios",
    cacheUri: "file:///var/mobile/Containers/Shared/AppShare",
    otherRootUris: ["file:///var/mobile/Containers/Data"],
  } as const;

  it.each([
    [
      "normalizes iOS private paths through shared roots",
      "file:///private/var/mobile/Containers/Shared/AppShare/file.bin",
      owned,
      true,
    ],
    [
      "does not own a file outside every shared root",
      "file:///var/mobile/Containers/Shared/Other/file.bin",
      owned,
      false,
    ],
  ] as const)("accepts %s on iOS", (_name, uri, input, expected) => {
    expect(isOwnedShareFileUri(uri, input)).toBe(expected);
  });

  const androidOwned = {
    platform: "android",
    cacheUri: "file:///data/user/0/team.appshare/cache",
    otherRootUris: ["file:///data/user/0/team.appshare/files"],
  } as const;

  it.each([
    [
      "owns the canonical Android cache copy",
      `file:///data/data/team.appshare/cache/expo-sharing/${uuid}/file.bin`,
      true,
    ],
    [
      "does not own a nested Android cache folder",
      `file:///data/data/team.appshare/cache/expo-sharing/${uuid}/nested/file.bin`,
      false,
    ],
    [
      "does not own another app's cache",
      `file:///data/data/team.other/cache/expo-sharing/${uuid}/file.bin`,
      false,
    ],
    [
      "does not own a non-UUID Android cache folder",
      "file:///data/data/team.appshare/cache/expo-sharing/not-a-uuid/file.bin",
      false,
    ],
  ] as const)("accepts %s on Android", (_name, uri, expected) => {
    expect(isOwnedShareFileUri(uri, androidOwned)).toBe(expected);
  });
});
