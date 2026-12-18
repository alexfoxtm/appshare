**Settings › Devices says which devices are connected now, and disconnects one (2026-12-18, branch `issue-391-devices-connected` from `mac/0.7.0` at e619c3cc).**

## What

Issue #391 (part of #133). Settings › Devices listed the paired devices with "last connected …",
Remove and rename, but never said which of them are connected right now, and the Mac had no way to
end one device's session without stopping every share.

- The host's snapshot now records each live connection's pairing key (`HostStatusSnapshot.Device.fingerprint`,
  from `ClientRoute.fingerprint`, the base64url string the trust list uses). The Devices pane matches it
  to `PairedDeviceSummary.id`: a connected row says **Connected now** instead of its last-connected
  line, offers **Disconnect** beside Rename and Remove, and VoiceOver announces it as
  "‹name›, connected now". A paired device that is not connected keeps its old row and no Disconnect.
- **Disconnect** calls `RemoteAccess.disconnect(fingerprint:)`: it cuts that key's sessions off
  (`cutOff`, the same first step as Remove), then closes them through `StreamServer.closeSessions`
  with a new kind 22 goodbye, `disconnected`, carrying a message and `reconnect: false`. The pairing
  is kept, so the device can connect again without pairing. **Remove** still unpairs.
- `StreamServer.closeSessions` gained a `Goodbye` overload (the `String` one forwards to it with
  `Goodbye(reason:)`), so a host-ended session can say why and whether to reconnect.

## Decisions

- A row is connected by its pairing fingerprint, not its name: two iPads of one name are two devices.
- A new goodbye reason, not `quit` or `removed`: the device keeps its saved Mac and does not redial
  by itself, and devices from 2026-09-25 on follow the message and `reconnect` for a reason they do
  not know (GoodbyePolicy), which the `goodbye` check pins for this one.
- The disconnect runs through the same revocation path as Remove (`closeSessions` marks the session
  revoked before the goodbye), so nothing it sends lands after the click; only its trust-list entry
  is left alone.
- Disconnect shows only for a row connected now: a device in its background hold is not connected,
  and #391 does not ask for it.

## Verified

- `swift build` (the whole Mac package) succeeds.
- `Tests/checks/run-all.sh status-text goodbye compatibility protocol`: all pass; `repo-rules`:
  11 of 11 rules hold.
- Previews rendered with `.build/debug/SillMenuBar --synthetic -SillRenderPreviews`:
  `pane-devices-connected-{light,dark}.png` show two connected rows (Connected now, Disconnect,
  Rename, Remove) and one unconnected row (last connected, no Disconnect).

## Untested for Noah

- No device was used: the Galaxy/iPad screenshot, a real Disconnect with the iPad still
  streaming and the Galaxy reconnecting, and VoiceOver on a real row are unproven. The preview
  render shows the layout; the host path is covered by the build and the pure checks only.
- The iPhone/iPad app is unchanged (Mac host only): a device build older than 2026-09-25 ignores
  `reconnect: false` for a reason it does not know and may dial again.
