# Scoped app audio (AppShare voice-chat reply)

In a one-window share, the Mac sends the approved app's sound to the grant's recipient only. It goes only
when the Mac's grant includes it and the device has armed voice chat for that same grant.

## Wire (additive; old peers unaffected)

- `Hello.scopedAudio` 1: the device plays scoped app sound. Its `audio` list must also contain `"aac-eld"`.
- `WindowList.scopedAudio`: the grant token (a lowercase UUID equal to the publication generation). It is
  sent only to the recipient, only while the grant has the app's sound, the hello advertised, and the Mac
  is unlocked.
- Kind 204 `ScopedAudioListen { grant, listen, subscription }`, device → host. Every `listen` true carries
  a fresh subscription UUID. A `listen` false names the current one. Any other token is ignored.
- Kind 43 `AudioFormat.grant` and `.subscription` carry the stamp of the epoch. Packets (type 2) are
  unchanged.

## Host

- The `AudioKey.scopedApp(pid, display, name, grant, subscription)` source is ScreenCaptureKit
  `SCContentFilter(display:including:[app])` for the approved pid, checked against its launch date and
  bundle ID. A new grant or a new arm means a new capture and a new epoch.
- `AudioPipeline` stamps each scoped message with `ScopedAudioStamp` when it is made.
- `StreamServer.sendScopedAudio` checks the live grant, the recipient, the current subscription, the
  lock and the hello on the network queue. It sends the stamp's format before the epoch's first packet.
  Anything stale is counted as `aud.scopedFenced`.
- Stop, revoke, a window switch, a lock or a recipient leaving clears the listen state
  (`ScopedPublication`). Send Audio and the Desktop never apply in scoped mode.
- Mac sheet: "Play this app's sound on the device for voice chat". It is off by default, and disabled
  unless the selected recipient's hello advertised the capability.
- Not done here: the device-side window picker (`WindowPickerControls`) carries no app-audio grant yet.

## Checks

`Tests/checks/scoped-audio` uses synthetic identities and no sound.
