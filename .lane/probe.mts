import { deriveMirrorChrome, deriveMatchRequestRect } from "./base/apps/mobile/src/features/mirror/mirrorChrome.ts";

const verticalHinge = (x: number, height: number) =>
  ({ orientation: "vertical", bent: true, rect: { x, y: 0, width: 8, height } }) as const;

const duo = {
  window: { width: 951, height: 669 },
  safeArea: { top: 0, bottom: 20, left: 0, right: 84 },
  platform: "ios" as const,
  hinge: verticalHinge(471, 669),
  duo: true,
  keyboardReservedHeight: 0,
};
console.log("duo resting chrome content:", deriveMirrorChrome(duo).content);
console.log("duo resting match rect:", deriveMatchRequestRect(duo));
console.log("duo IME 300 chrome content:", deriveMirrorChrome({ ...duo, keyboardReservedHeight: 300 }).content);
console.log("duo IME 300 match rect:", deriveMatchRequestRect({ ...duo, keyboardReservedHeight: 300 }));
console.log("duo keysOpen chrome content:", deriveMirrorChrome({ ...duo, keysOpen: true }).content);
console.log("duo keysOpen match rect:", deriveMatchRequestRect({ ...duo, keysOpen: true }));

// Android with a banner, IME up vs resting
const android = {
  window: { width: 390, height: 844 },
  safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
  platform: "android" as const,
  hinge: null,
  keyboardReservedHeight: 0,
  bannerHeight: 52,
};
console.log("android resting chrome:", deriveMirrorChrome(android));
console.log("android resting match:", deriveMatchRequestRect(android));
console.log("android IME 336 match:", deriveMatchRequestRect({ ...android, keyboardReservedHeight: 336 }));
console.log("android IME 336 chrome content:", deriveMirrorChrome({ ...android, keyboardReservedHeight: 336 }).content);
