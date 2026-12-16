# Mirror focus keyboard: seam and integration plan

Status: the pure policy and the permission-gated adapter are landed in
`ios/MirrorFocusPolicy.swift` with the offline probe
`tests/MirrorFocusPolicyProbe.swift`. The shared Mirror integration is
**serialized for later**: this lane did not edit `MirrorSession`,
`AppShareMirrorView`, `MirrorStage`, the JS capsule or any network file. This
document is the handoff for the lane that owns that integration.

## Owners

| Owner | Owns | Must not |
| --- | --- | --- |
| Host Mac app | Publishes focus notifications: editability, an opaque editor identity, a monotonic sequence. It never sends field text for the keyboard. | Decide whether the iOS keyboard is shown, or use field text/geometry as the identity. |
| `MirrorSession` (native) | Connection, route focus, control lease, `controlEpoch`, `keyboardEpoch`, `keyboardPresentation`, the `setKeyboard(owner:focus:visible:revision:isAppActive:)` authority check. | Interpret focus editability itself, or let a stale lease keep the keyboard. |
| `MirrorFocusPolicy` + `MirrorFocusEventAdapter` (this seam) | The pure show/hide decision, manual-Hide suppression bound to one editor identity, sequence ordering, scope isolation. | Touch UIKit, the responder, the lease or any field content. |
| `AppShareMirrorView` / `MirrorKeyboardBridge` | The one UIKit responder, `show()`/`discard()`, `onResign`, held-key balance. | Open the keyboard on its own; it executes a decision. |
| JS `useMirrorSession` / `MirrorControlCapsule` | The user's Keyboard toggle (`toggleKeyboard` → `setRouteKeyboard`). | Duplicate the focus policy in JS. |
| `MirrorStage` | Layout and display. | Own the keyboard. |

## The seam

```swift
MirrorFocusScope(session: String, lease: String)
MirrorFocusEvent(scope: MirrorFocusScope, sequence: UInt64, editor: String?, kind: .editable/.notEditable/.unknown)
MirrorFocusPolicy
  connect(scope:) / apply(event:) / manualHide() / explicitShow()
  hide() / reject(scope:sequence:) / blur(scope:) / teardown(scope:) / teardown()

protocol MirrorFocusPermission { func permitsFocusKeyboard(scope:) -> Bool }

MirrorFocusEventAdapter
  mount(scope:) / unmount()
  receive(event:) / manualHide() / explicitShow()
  permissionChanged() / blur()
```

Rules the seam enforces:

- **Sequence is ordering only, and must increase.** A bigger sequence for the
  same editor is a repeat: it never clears a manual Hide. An equal sequence is
  a repeat too and changes nothing, even when it claims a different editor or
  kind. Only an identity change, a definite non-editor focus, a blur/re-entry,
  a scope reset or explicit Show clears Hide.
- **Editor identity is opaque and scoped.** It is meaningful only inside one
  `MirrorFocusScope` (session + lease). It is never field text, geometry or
  content. A lease change or unmount drops it.
- **A nil identity is not a change.** It forgets the known editor and turns a
  bound Hide into an unresolved one, because a later identity cannot be
  confirmed as a different editor. No identity, no clearing: unresolved Hide
  survives re-published focus until blur, re-entry or explicit Show.
- **Unknown never acts.** It never opens, never closes, never clears Hide. It
  does drop the confirmed editor identity, so a later Hide cannot bind to an
  editor the host no longer confirms.
- **Permission gates every show.** No event opens the keyboard without the
  grant; a revoke hides immediately and keeps the editor and Hide (a new lease
  arrives as a new scope).
- **A denied event is content-blind.** While the grant is absent, an event
  only advances the replay watermark: its claimed editor, kind or blur can
  never change state, and its sequence cannot be replayed to open later.

## Scope construction from the real identities

The adapter treats both strings as opaque. The integrating owner should build:

- `session` from the connection identity (`MirrorSession.ownerToken`) or the
  mounted route focus (`MirrorRouteFocus.id`), whichever is stable for the
  mounted surface.
- `lease` from the control lease (`MirrorControlLease`): `controlScope` plus
  `grantedGeneration` (or `epoch`/`presentation`). A changed lease must produce
  a changed scope, so editor identities from the old lease are never compared.

The host's editor identity is its own opaque token (for example an
accessibility element identifier hashed inside the host). If the host cannot
produce one, it sends `nil`; the keyboard then stays hidden after a manual Hide
until blur, re-entry or explicit Show.

## Scope lifecycle

A lease replacement is a scope replacement: the integrator **must**
`unmount()` the adapter and `mount(scope:)` it again with the new scope. The
same applies to a session change. Never keep the old lease mounted while
events for the new lease arrive: `MirrorFocusScope` equality includes the
lease, so the adapter would reject every new event and an editor identity from
the old lease would never be compared with the new one. `mount()` is not an
in-place adopt; `unmount()` first is the contract.

## Integration flow (for the later lane)

1. **Mount.** When `AppShareMirrorView` attaches to a live picture and control
   lease, create `MirrorFocusEventAdapter(permission:)` and call
   `mount(scope:)` with the scope above. One adapter per mounted surface.
2. **Permission.** Implement `MirrorFocusPermission` against the same read
   `MirrorSession.setKeyboard` uses: an armed lease for this focus, the exact
   owner/revision, and the app active. Read it live; never cache a yes.
3. **Inbound focus.** The host event arrives through the session (wire kind
   owned by the network lane). Validate it against `MirrorRouteFocus` and the
   lease, then call `adapter.receive(event:)`. Apply `.showKeyboard` through
   the existing `MirrorKeyboardBridge.show()` path and `.hideKeyboard` through
   `discard()`/`retireKeyboardGeneration()`; do not bypass `setKeyboard`.
4. **Manual Hide.** `useMirrorSession.toggleKeyboard` → `setRouteKeyboard(
   visible: false)` → `MirrorSession.setKeyboard` → view hides → 
   `adapter.manualHide()`. Explicit Show is the same path with `visible: true`
   followed by `adapter.explicitShow()` (still permission-gated).
5. **Resign.** `MirrorKeyboardBridge.onResign` already lands in
   `AppShareMirrorView.keyboardResigned(generation:)`; call `adapter.blur()`
   there so a system dismissal closes the generation.
6. **Revoke.** Every control stop, denial, pause or authorization loss that
   retires the lease calls `adapter.permissionChanged()`. It hides now; a
   restored grant resumes the same lifetime. A new lease is a new scope and
   goes through `unmount()`/`mount()`.
7. **Session end.** Disconnect, view teardown or a route change calls
   `adapter.unmount()`. A new mount starts a fresh lifetime.

## Teardown boundaries

| Boundary | Call | Result |
| --- | --- | --- |
| Control grant revoked / app backgrounded | `permissionChanged()` | Hide; editor and Hide kept for the same lease |
| Route blur | `blur()` | Hide; lifetime cleared; next focus is a re-entry |
| Disconnect / view unmount / session change | `unmount()` | Hide and reset everything |
| System keyboard resignation | `blur()` | Hide is already done by UIKit; lifetime clears |

## What must not happen in the integration

- Do not use `keyboardEpoch` as the editor identity: it changes on every hide.
- Do not compare AX elements across leases, or use field text, frames or
  content as the identity.
- Do not let a bigger sequence imply a new focus.
- Do not show the keyboard from JS, and do not keep a second show/hide state in
  the capsule.
- Do not treat `unknown` as editable or as a reason to dismiss.

## Open questions for the integration lane

- The host wire format for focus notifications is not defined yet (network
  owner). The seam needs `scope/sequence/editor/kind` only.
- Identity stability across host re-publications: conservative Hide is the
  contract when it is absent, but a flaky identity would make Hide sticky.
- One adapter is one mounted surface; iPad multi-window needs one per surface.
- The hardware-keyboard path still goes through `MirrorKeyboardBridge`; the
  policy decides visibility only and does not touch input views.

## Evidence

`tests/MirrorFocusPolicyProbe.swift` covers the pure policy and a synthetic
mounted surface: repeat tap on the same editor keeps Hide, a genuinely
different field clears it, revoke dismisses without changing editor or Hide, a
session change resets and foreign events are ignored, and no-identity events
keep Hide until re-entry. Three regressions pin the edges: a nil identity never
rebinds Hide to the previous editor and a later discovery of B is not a
confirmed change, an equal conflicting sequence changes nothing, and a denied
event only advances the replay watermark.
Run:

```sh
swiftc apps/mobile/modules/appshare-mirror/ios/MirrorFocusPolicy.swift \
  apps/mobile/modules/appshare-mirror/tests/MirrorFocusPolicyProbe.swift \
  -o /tmp/MirrorFocusPolicyProbe && /tmp/MirrorFocusPolicyProbe
```
