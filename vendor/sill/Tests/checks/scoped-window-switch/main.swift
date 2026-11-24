import Foundation

var count = 0
var failures = 0
func check(_ condition: Bool, _ description: String) {
    count += 1
    if !condition {
        print("FAIL: \(description)")
        failures += 1
    }
}

let main: UInt32 = 41
let settings: UInt32 = 42
let extra: UInt32 = 43
let other: UInt32 = 231
let strip: UInt32 = 410
let helper: UInt32 = 520

func window(_ title: String?, pid: Int32 = 701, height: Double = 608) -> CatalogWindows.Window {
    .init(title: title, appName: "Fixture", bundleID: "example.fixture", pid: pid, layer: 0,
          width: 600, height: height)
}

let candidates = [
    main: window(nil), settings: window("Settings"), extra: window("Document"),
    other: window("Other", pid: 171), strip: window(nil, height: 30), helper: window("LayerProbeParent"),
]
func listed(_ ids: [UInt32], sameLaunch: Bool = true) -> Set<UInt32> {
    Set(ids.filter {
        candidates[$0].map { CatalogWindows.scopedSibling($0, ownPID: 999, pid: 701, sameLaunch: sameLaunch) } == true
    })
}

let all = [main, settings, extra, other, strip, helper]
check(listed(all) == [main, settings, extra], "only the shared app's real listable windows qualify, including untitled ones")
check(listed(all, sameLaunch: false).isEmpty, "a recycled PID cannot supply a window")

var follow = CatalogWindows.ScopedFollow()
check(follow.observe(order: [main], listed: listed([main]), active: main) == nil, "the opening baseline does not follow")
check(follow.observe(order: [other, strip, helper, settings, main], listed: listed(all), active: main) == settings,
      "a newly visible sibling is followed with no click or AX evidence")
check(follow.observe(order: [settings, main], listed: [main], active: main) == nil, "a catalog omission cannot create a follow")
check(follow.observe(order: [settings, main], listed: listed(all), active: main) == nil, "the catalog recovering does not flap")
check(follow.observe(order: [main], listed: listed(all), active: main) == nil, "an off-screen retained ID is absent")
check(follow.observe(order: [settings, main], listed: listed(all), active: main) == settings,
      "the retained Settings ID can be newly on screen again")
follow.switched(from: settings)
check(follow.observe(order: [main], listed: listed(all), active: main) == nil
      && follow.observe(order: [settings, main], listed: listed(all), active: main) == nil,
      "an explicit switch away is respected across restacking and a visibility cycle")
check(follow.observe(order: [settings, extra, main], listed: listed(all), active: main) == extra,
      "another newly visible sibling can be followed even behind an existing one")
follow.switched(from: main)
check(follow.fallback(order: [settings, main], active: extra) == main, "closing returns to the most recent live selection")
check(follow.fallback(order: [], active: extra) == nil, "closing without a replacement yields no window")
_ = follow.observe(order: [main, settings], listed: listed(all), active: extra)
follow.switched(from: extra, closing: true)
check(follow.observe(order: [extra, main, settings], listed: listed(all), active: main) == extra,
      "closing and falling back does not suppress a later reopen of the same window")

let hello = Hello(protocol: SillProtocol.current)
let legacy = CatalogWindows.ScopedSwitchMode(live: hello.scopedWindowSwitch == 1, legacy: true)
let disabled = CatalogWindows.ScopedSwitchMode(live: false, legacy: false)
let live = CatalogWindows.ScopedSwitchMode(live: true, legacy: true)
let grantID = UUID()
let scope = live.scope(grantID)!
check(legacy == .reconnect && legacy.scope(grantID) == nil
      && !legacy.acceptsPick(settings, active: main, listed: listed(all)), "legacy follow reconnects and never advertises live pick")
check(disabled == .disabled && disabled.scope(grantID) == nil, "a peer without either capability receives no new field")
check(live == .live && live.acceptsPick(settings, active: main, listed: listed(all)), "the opted-in peer selects a live rebind")
check(!live.acceptsPick(main, active: main, listed: listed(all))
      && !live.acceptsPick(other, active: main, listed: listed(all))
      && !live.acceptsPick(strip, active: main, listed: listed(all))
      && !live.acceptsPick(settings, active: main, listed: listed(all, sameLaunch: false)), "active, foreign, helper and relaunched picks are refused")

let payload = ScopedWindowSwitch.encode(Wire.encode(StreamSource.window(settings)), scope: scope)
check(ScopedWindowSwitch.selection(payload, scope: scope) == settings, "kind 6 carries the existing window source and live scope")
check(ScopedWindowSwitch.selection(Wire.encode(StreamSource.window(settings)), scope: scope) == nil
      && ScopedWindowSwitch.selection(payload, scope: UUID().uuidString.lowercased()) == nil
      && ScopedWindowSwitch.selection(ScopedWindowSwitch.encode(Wire.encode(StreamSource.desktop), scope: scope), scope: scope) == nil,
      "unstamped, stale and Desktop requests are refused")

let publication = ScopedPublication()
let connection = ObjectIdentifier(NSObject.self)
let stranger = ObjectIdentifier(NSString.self)
let before = ScopedPublication.Grant(generation: grantID, recipient: connection, clipboard: true,
                                     microphone: true, control: true, appAudio: true)
publication.prepare(before)
check(publication.activate(grantID) && publication.allows(.frame, to: connection, generation: grantID),
      "the original grant is streaming to its recipient")
let nextID = UUID()
let after = ScopedPublication.Grant(generation: nextID, recipient: connection, clipboard: before.clipboard,
                                    microphone: before.microphone, control: before.control, appAudio: before.appAudio)
check(publication.revoke(grantID), "the old generation is retired")
publication.prepare(after)
check(!publication.allows(.frame, to: connection, generation: nextID), "prepared capture is private until publication")
check(publication.activate(nextID) && publication.allows(.frame, to: connection, generation: nextID)
      && !publication.allows(.frame, to: connection, generation: grantID)
      && !publication.allows(.frame, to: stranger, generation: nextID),
      "the live picture rotates generations on the same recipient connection")
let click = InputEvent.pointer(.leftUp, x: 0.25, y: 0.75)
let stampedClick = ScopedWindowSwitch.encode(Wire.encode(click), scope: scope)
check(Wire.decode(InputEvent.self, from: stampedClick) == click && ScopedWindowSwitch.matches(stampedClick, scope: scope),
      "a stamped click still decodes as the existing kind 8 input")
check(!ScopedWindowSwitch.matches(stampedClick, scope: live.scope(nextID)!)
      && ScopedWindowSwitch.selection(payload, scope: live.scope(nextID)!) == nil,
      "old input and picks cannot cross a rebind")

print("scoped-window-switch: \(count) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
