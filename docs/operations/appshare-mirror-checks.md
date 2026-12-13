# Testing AppShare connection and mirror races

Use a fake transport that can pause each open, send and close independently.
Record calls, the active transport and the states observed by the caller.
Advance each step only after observing the preceding event. A correct final
screen can hide a second open or a stale callback.

These cases exercise the [mirror session](../../apps/mobile/modules/appshare-mirror/README.md)
and [link](../../apps/mobile/modules/appshare-link/README.md) separately.
The [host 317 interface](../../apps/mobile/modules/appshare-mirror/t3-mirror-spec/interface.md)
provides historical geometry examples. For build checks, see
[AppShare Home](appshare-mobile.md).

## Replace a connection during open

For a transport that serializes opens, hold A inside `open`. Request B and
wait for `connecting(B)` while A is still paused. Only A should have reached
the transport.

| Intervention | Expected transport order |
| --- | --- |
| A succeeds after B takes ownership | Open A, close A, open B |
| C replaces B before A succeeds | Open A, close A, open C |
| A fails and leaves no active connection | Failed open A, open B |
| A’s caller cancels while B waits, then A succeeds | Open A, close A, open B |

Check both the published connection and the transport’s active peer. An
ownership check after opening can suppress a stale success on screen while
leaving the wrong peer connected.

Android Home uses individual connection tickets. Let the first call time
out, cancel it, or destroy its owner. Hold the retired ticket inside close.
Connect a second peer and verify its first message before releasing the
old close. The old ticket closes once and the new connection stays live.
See [MirrorHomeBindingTest](../../apps/mobile/modules/appshare-mirror/android/src/test/java/expo/modules/appsharemirror/MirrorHomeBindingTest.kt).

## Separate share completion from send completion

Pause the send completion and deliver a frame for the selected share.
Record when the caller receives success. A later transport failure may
close the session, but the original call must settle only once. Reverse
the order and check that a failed request leaves `starting` and a late
frame cannot revive it. Repeat with a replacement share pending. Only the
new share’s frame can resolve its request.

Hold a disconnect inside close. Check that a new share cannot start on the
retired connection and that an old close completion cannot overwrite a
newer connection.

## Exercise identity failure through the supervisor

Have the fake native link return a session with a mismatched peer key.
Observe that the session closes once before the underlying bridge is
released. Send foreground and network-change notifications, then advance
the test clock. Count opens before and after explicit retry. Checking only
the initial blocked state misses an unintended automatic redial.
