// iOSClient/ScopedSliderModel.swift: which list makes a tagged release and kind 219 live, which `open` a release may
// get, one `set` per changed release on continuous and unevenly stepped sliders, which `result` still applies, when a
// touch on the native control sends at all, and readouts that keep the Mac's precision.
import Foundation

var fails = 0, passes = 0
func check(_ ok: Bool, _ name: String) { if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") } }
func token(_ n: Int) -> String { String(format: "90000000-0000-4000-8000-%012d", n) }
extension ScopedSliderModel {
    /// A link that takes every set, unless a check hands `set` its own.
    mutating func set(_ value: Double, liveScope: String?, route: String?, edit: String) -> ScopedSlider? {
        set(value, liveScope: liveScope, route: route, edit: edit) { _ in true }
    }
}

let scope = token(1), otherScope = token(2), route = "c1|1.0|window(11)|g1"
func list(slider: Bool = true, tap: Int? = ScopedFieldTap.generation, tapScope: String? = scope,
          active: StreamSource = .window(11), scoped: Bool = true) -> WindowList {
    var list = WindowList(macName: "Fixture", windows: [], active: active)
    list.scopedWindow = scoped
    list.scopedFieldTap = tap
    list.fieldTapScope = tapScope
    list.scopedSlider = slider ? ScopedSlider.generation : nil
    return list
}
check(ScopedSliderModel.tapScope(in: list(), paired: true) == scope
      && ScopedSliderModel.offersSlider(in: list(), paired: true), "a paired shared window with both offers: tagged, live")
check(ScopedSliderModel.tapScope(in: list(slider: false), paired: true) == scope
      && !ScopedSliderModel.offersSlider(in: list(slider: false), paired: true), "tagging alone: releases tagged, no slider")
check(ScopedSliderModel.tapScope(in: list(), paired: false) == nil
      && ScopedSliderModel.tapScope(in: list(tap: nil), paired: true) == nil
      && ScopedSliderModel.tapScope(in: list(tapScope: "Not-A-Token"), paired: true) == nil
      && ScopedSliderModel.tapScope(in: list(active: .desktop), paired: true) == nil
      && !ScopedSliderModel.offersSlider(in: list(scoped: false), paired: true),
      "unpaired, an old host, a malformed scope, a desktop or no shared window: untagged and no slider")

func open(tap: String, scope s: String = scope, value: Double = 50, allowed: [Double]? = nil, target: Int = 10) -> ScopedSlider {
    .open(scope: s, target: token(target), tap: tap, value: value, minimum: 0, maximum: 100, allowed: allowed, label: "Volume")
}
func result(edit: String, status: ScopedSlider.Status, value: Double?, target: Int = 10) -> ScopedSlider {
    .result(scope: scope, target: token(target), edit: edit, status: status, value: value)
}

// Admission of an open.
var model = ScopedSliderModel()
check(!model.open(open(tap: token(100)), liveScope: scope, route: route) && model.adjustment == nil,
      "no tagged release yet: an open is dropped")
model.tapped(token: token(100), scope: scope, route: route)
model.tapped(token: token(101), scope: scope, route: route)
check(!model.open(open(tap: token(100)), liveScope: scope, route: route), "the open of an earlier release is dropped")
check(!model.open(open(tap: token(101)), liveScope: scope, route: "c1|1.0|window(12)|g2"),
      "the route changed since the release (another window): dropped")
check(!model.open(open(tap: token(101), scope: otherScope), liveScope: otherScope, route: route),
      "another share scope than the release's: dropped")
check(!model.open(open(tap: token(101)), liveScope: nil, route: route), "kind 219 not live: dropped")
check(!model.open(.open(scope: scope, target: token(10), tap: token(101), value: 150, minimum: 0, maximum: 100,
                        allowed: nil, label: nil), liveScope: scope, route: route), "a value outside its bounds: dropped")
check(model.open(open(tap: token(101)), liveScope: scope, route: route) && model.adjustment?.macValue == 50
      && model.adjustment?.label == "Volume", "the latest release's open on its scope and route opens at the Mac's value")
check(!model.open(open(tap: token(101), target: 11), liveScope: scope, route: route) && model.adjustment?.target == token(10),
      "a second open for the same release: dropped")

// Continuous: one set per changed release, the Mac's readback wins.
check(model.set(50, liveScope: scope, route: route, edit: token(200)) == nil, "released where the Mac is: nothing sent")
let first = model.set(73.4, liveScope: scope, route: route, edit: token(201))
check(first == .set(scope: scope, target: token(10), edit: token(201), value: 73.4) && model.adjustment?.pending?.edit == token(201),
      "released at 73.4: one set")
check(model.set(73.4, liveScope: scope, route: route, edit: token(202)) == nil, "the same value again while it is pending: nothing")
check(model.set(140, liveScope: scope, route: route, edit: token(203))?.value == 100, "past the maximum: the maximum")
check(!model.result(result(edit: token(201), status: .set, value: 73)) && model.adjustment?.pending?.edit == token(203),
      "the earlier set's late result changes nothing")
check(model.result(result(edit: token(203), status: .set, value: 99.5)) && model.adjustment?.macValue == 99.5
      && model.adjustment?.pending == nil && model.adjustment?.status == .set, "the latest result: the Mac's readback")
check(!model.result(result(edit: token(203), status: .set, value: 10)), "a repeated result: dropped")
check(model.set(25, liveScope: scope, route: route, edit: token(205)) != nil
      && model.result(result(edit: token(205), status: .unchanged, value: 25)) && model.adjustment?.macValue == 25,
      "unchanged: the value it holds")
check(model.set(20, liveScope: scope, route: route, edit: token(204)) != nil
      && model.result(result(edit: token(204), status: .refused, value: 25)) && model.adjustment?.macValue == 25
      && model.adjustment?.confirmed == true && model.adjustment?.status == .refused && model.adjustment?.retired == true
      && model.adjustment?.note == "The Mac kept 25." && model.set(30, liveScope: scope, route: route, edit: token(216)) == nil,
      "refused with its readback: the Mac's value it read back, and nothing more is sent")

// Uneven steps.
let ticks: [Double] = [0, 1, 2, 5, 10, 25, 50, 100]
model.tapped(token: token(102), scope: scope, route: route)
check(model.adjustment == nil, "a newer tagged release ends the open adjustment")
check(model.open(open(tap: token(102), value: 5, allowed: ticks, target: 12), liveScope: scope, route: route),
      "an unevenly stepped slider opens")
let stepped = model.adjustment!
check(stepped.snapped(3.4) == 2 && stepped.snapped(3.6) == 5 && stepped.snapped(38) == 50 && stepped.snapped(-7) == 0,
      "a drag lands on the nearest allowed value")
check(stepped.stepped(from: 5, up: true) == 10 && stepped.stepped(from: 5, up: false) == 2
      && stepped.stepped(from: 100, up: true) == 100 && stepped.stepped(from: 0, up: false) == 0,
      "an adjustment step is the next allowed value, held at the ends")
check(model.set(37, liveScope: scope, route: route, edit: token(206))?.value == 25, "released between ticks: the nearest tick is sent")
check(model.result(result(edit: token(206), status: .set, value: 50, target: 12)) && model.adjustment?.macValue == 50,
      "the Mac snapped it elsewhere: its readback shows")
check(model.set(51, liveScope: scope, route: route, edit: token(207)) == nil, "a drag back onto the Mac's tick: nothing sent")
check(stepped.readout(2) == "2" && stepped.readout(25) == "25"
      && ScopedSliderModel.Adjustment(scope: scope, target: token(13), route: route, minimum: 0, maximum: 1, allowed: [0, 0.25, 1],
                                      label: nil, macValue: 0).readout(0.25) == "0.25", "readouts as short as exact")

// Scope, route and dismissal.
model.keep(liveScope: scope, route: route)
check(model.adjustment != nil, "the same scope and route keep it")
model.keep(liveScope: otherScope, route: route)
check(model.adjustment == nil && model.set(10, liveScope: otherScope, route: route, edit: token(208)) == nil,
      "a new share scope ends it: nothing sent")
model.tapped(token: token(103), scope: scope, route: route)
_ = model.open(open(tap: token(103), target: 14), liveScope: scope, route: route)
check(model.set(60, liveScope: scope, route: "c1|1.0|window(12)|g2", edit: token(209)) == nil, "another route: nothing sent")
let pending = model.set(60, liveScope: scope, route: route, edit: token(210))
model.end()
check(pending != nil && model.adjustment == nil && !model.result(result(edit: token(210), status: .set, value: 60, target: 14))
      && model.set(70, liveScope: scope, route: route, edit: token(211)) == nil,
      "closed with a set pending: its result and any later release change nothing")

// A touch on the native control (`Drag`): only a lift that ends somewhere new sends.
let fine = ScopedSliderModel.Adjustment(scope: scope, target: token(15), route: route, minimum: 0, maximum: 1, allowed: nil,
                                        label: nil, macValue: 0.25049)
let thumb = Double(Float(fine.position(of: 0.25049)))
var touch = ScopedSliderModel.Drag(position: thumb, value: 0.25049)
check(touch.released == nil, "touching the thumb and lifting: nothing sent")
touch.moved(to: 0.6, on: fine)
touch.moved(to: thumb, on: fine)
check(touch.released == nil && touch.value == 0.25049, "dragged away and back onto the starting position: nothing sent, the Mac's value shown")
touch.moved(to: Double(Float(0.7504)), on: fine)
check(touch.released == 0.75, "lifted elsewhere: that value, on the drag's step")

// Two lifts before any result, the second back on the Mac's first value: the second choice stands.
model.tapped(token: token(104), scope: scope, route: route)
check(model.open(.open(scope: scope, target: token(16), tap: token(104), value: 0.25, minimum: 0, maximum: 1, allowed: nil,
                       label: nil), liveScope: scope, route: route), "a 0–1 slider opens at 0.25")
let away = model.set(0.75, liveScope: scope, route: route, edit: token(212))
let back = model.set(0.25, liveScope: scope, route: route, edit: token(213))
check(away?.value == 0.75 && back?.value == 0.25 && model.adjustment?.shown == 0.25,
      "dragged to 0.75, then back to 0.25 before its result: both sent, 0.25 shown")
check(!model.result(.result(scope: scope, target: token(16), edit: token(212), status: .set, value: 0.75))
      && model.adjustment?.shown == 0.25 && model.adjustment?.pending?.edit == token(213),
      "the first set's late result does not overwrite the second choice")
check(model.result(.result(scope: scope, target: token(16), edit: token(213), status: .set, value: 0.25))
      && model.adjustment?.macValue == 0.25 && model.adjustment?.confirmed == true, "the second set's result applies")

// A write without a readback: unconfirmed, retired, never retried.
_ = model.set(0.5, liveScope: scope, route: route, edit: token(214))
check(model.result(.result(scope: scope, target: token(16), edit: token(214), status: .set, value: nil))
      && model.adjustment?.confirmed == false && model.adjustment?.retired == true && model.adjustment?.status == .set,
      "set without a readback: unconfirmed and retired, the old value not shown as the Mac's")
check(model.set(0.6, liveScope: scope, route: route, edit: token(215)) == nil
      && model.set(0.5, liveScope: scope, route: route, edit: token(217)) == nil, "after it nothing is sent or retried")

// Exact ticks and precision.
let tiny = ScopedSliderModel.Adjustment(scope: scope, target: token(17), route: route, minimum: 0, maximum: 100,
                                        allowed: [0, 0.00000001, 100], label: nil, macValue: 0)
check(tiny.snapped(0.00000001) == 0.00000001 && tiny.position(of: 0.00000001) == 1 && tiny.value(at: 1) == 0.00000001
      && tiny.readout(0.00000001) != tiny.readout(0), "an advertised tick is matched exactly and reads apart from its neighbour")
let uneven = ScopedSliderModel.Adjustment(scope: scope, target: token(18), route: route, minimum: 0, maximum: 100,
                                          allowed: ticks, label: nil, macValue: 5)
check(uneven.positions == 0...7 && uneven.position(of: 5) == 3 && uneven.value(at: 3.4) == 5 && uneven.value(at: 2.6) == 5
      && uneven.value(at: -1) == 0 && uneven.value(at: 9) == 100, "uneven ticks sit at even positions on the control")
let percent = ScopedSliderModel.Adjustment(scope: scope, target: token(19), route: route, minimum: 0, maximum: 100,
                                           allowed: nil, label: nil, macValue: 25.4)
let small = ScopedSliderModel.Adjustment(scope: scope, target: token(20), route: route, minimum: 0, maximum: 0.01,
                                         allowed: [0, 0.002, 0.01], label: nil, macValue: 0.002)
check(percent.readout(25.4) == "25.4" && percent.value(at: 25.43) == 25.4 && small.readout(0.002) == "0.002"
      && percent.readout(25) == "25", "readouts keep the Mac's 25.4 and 0.002")

// 0.25 → 0.75 with its result held, a drag toward 0.9 cancelled, then a deliberate drag back to 0.25: the cancelled
// touch shows the pending 0.75 again and sends nothing, and 0.25 goes once.
model.tapped(token: token(105), scope: scope, route: route)
_ = model.open(.open(scope: scope, target: token(21), tap: token(105), value: 0.25, minimum: 0, maximum: 1, allowed: nil,
                     label: nil), liveScope: scope, route: route)
let live = model.adjustment!
var outward = ScopedSliderModel.Drag(position: live.position(of: live.shown), value: live.shown)
outward.moved(to: 0.75, on: live)
let toward = model.set(outward.released!, liveScope: scope, route: route, edit: token(218))
let pendingShown = model.adjustment!.shown
let cancelled = ScopedSliderModel.Drag(position: model.adjustment!.position(of: pendingShown), value: pendingShown)
var cancelling = cancelled
cancelling.moved(to: 0.9, on: model.adjustment!)
// UIKit's .touchCancel: the card shows the adjustment's latest value and calls nothing.
var cancelSends = 0
let afterCancel = cancelling.ended(lifted: false, on: model.adjustment!) { _ in cancelSends += 1; return true }
check(toward?.value == 0.75 && cancelling.value == 0.9 && afterCancel == 0.75 && cancelSends == 0
      && model.adjustment?.pending?.edit == token(218), "a cancelled drag toward 0.9 goes back to the pending 0.75 and sends nothing")
var deliberate = ScopedSliderModel.Drag(position: model.adjustment!.position(of: 0.75), value: 0.75)
deliberate.moved(to: 0.25, on: model.adjustment!)
let backSet = model.set(deliberate.released!, liveScope: scope, route: route, edit: token(219))
check(backSet?.value == 0.25 && model.set(0.25, liveScope: scope, route: route, edit: token(220)) == nil
      && !model.result(.result(scope: scope, target: token(21), edit: token(218), status: .set, value: 0.75))
      && model.adjustment?.shown == 0.25, "the deliberate return to 0.25 goes once, and the held 0.75 result is stale")

// 0.75 pending, a second drag toward 0.9, and 0.75's result reads back 0.65 while that finger is down: a cancel, or a
// lift where the touch began, shows the Mac's 0.65, not the 0.75 from touch-down, and sends nothing.
model.tapped(token: token(106), scope: scope, route: route)
_ = model.open(.open(scope: scope, target: token(22), tap: token(106), value: 0.25, minimum: 0, maximum: 1, allowed: nil,
                     label: nil), liveScope: scope, route: route)
_ = model.set(0.75, liveScope: scope, route: route, edit: token(221))
var sent: [Double] = []
func release(_ value: Double, edit: Int) -> Bool {
    model.set(value, liveScope: scope, route: route, edit: token(edit)) { sent.append($0.value!); return true } != nil
}
var during = ScopedSliderModel.Drag(position: model.adjustment!.position(of: 0.75), value: model.adjustment!.shown)
during.moved(to: 0.9, on: model.adjustment!)
_ = model.result(.result(scope: scope, target: token(22), edit: token(221), status: .set, value: 0.65))
check(during.ended(lifted: false, on: model.adjustment!) { release($0, edit: 222) } == 0.65 && sent.isEmpty,
      "a result during the drag, then cancelled: the Mac's 0.65 shows and nothing is sent")
_ = release(0.9, edit: 223)
var awayAndBack = ScopedSliderModel.Drag(position: model.adjustment!.position(of: 0.9), value: model.adjustment!.shown)
awayAndBack.moved(to: 0.4, on: model.adjustment!)
awayAndBack.moved(to: model.adjustment!.position(of: 0.9), on: model.adjustment!)
_ = model.result(.result(scope: scope, target: token(22), edit: token(223), status: .set, value: 0.85))
check(awayAndBack.ended(lifted: true, on: model.adjustment!) { release($0, edit: 224) } == 0.85 && sent == [0.9],
      "a result during the drag, then lifted where it began: the Mac's 0.85 shows and nothing more is sent")
_ = release(0.5, edit: 225)
var retiring = ScopedSliderModel.Drag(position: model.adjustment!.position(of: 0.5), value: model.adjustment!.shown)
retiring.moved(to: 0.3, on: model.adjustment!)
_ = model.result(.result(scope: scope, target: token(22), edit: token(225), status: .refused, value: 0.85))
check(retiring.ended(lifted: true, on: model.adjustment!) { release($0, edit: 226) } == 0.85 && sent == [0.9, 0.5],
      "refused during the drag, then lifted elsewhere: nothing sent, the Mac's 0.85 shows")

// The link would not take a set (its connection held for a move): nothing awaits a result, the note says so, and the
// same value can be released again once it takes it.
model.tapped(token: token(107), scope: scope, route: route)
_ = model.open(.open(scope: scope, target: token(23), tap: token(107), value: 0.25, minimum: 0, maximum: 1, allowed: nil,
                     label: nil), liveScope: scope, route: route)
var offered = 0
check(model.set(0.8, liveScope: scope, route: route, edit: token(227)) { _ in offered += 1; return false } == nil
      && offered == 1 && model.adjustment?.pending == nil && model.adjustment?.shown == 0.25
      && model.adjustment?.undelivered == true && model.adjustment?.note == "Couldn't send that to the Mac. Try again.",
      "the link refused 0.8: nothing pending, 0.25 shown, and the note says it was not sent")
var held = ScopedSliderModel.Drag(position: model.adjustment!.position(of: 0.25), value: model.adjustment!.shown)
held.moved(to: 0.8, on: model.adjustment!)
check(held.ended(lifted: true, on: model.adjustment!) { _ in false } == 0.25,
      "the touch whose set the link refused goes back to the 0.25 shown")
let retried = model.set(0.8, liveScope: scope, route: route, edit: token(228))
check(retried?.value == 0.8 && model.adjustment?.pending?.edit == token(228) && model.adjustment?.undelivered == false
      && model.adjustment?.note == "Setting on the Mac…", "0.8 released again on a live link: sent once")
check(model.set(0.6, liveScope: scope, route: route, edit: token(229)) { _ in false } == nil
      && model.adjustment?.pending?.edit == token(228) && model.adjustment?.shown == 0.8 && model.adjustment?.undelivered == true,
      "with 0.8 in flight the link refused 0.6: 0.8 still awaits its result")
check(model.result(.result(scope: scope, target: token(23), edit: token(228), status: .set, value: 0.8))
      && model.adjustment?.macValue == 0.8 && model.set(0.8, liveScope: scope, route: route, edit: token(230)) == nil
      && model.adjustment?.undelivered == false && model.adjustment?.note == nil,
      "0.8's result applies; a release where the Mac is clears the note and sends nothing")

// Refused with no readback: the Mac may have changed the field, so no value is named as the one it kept.
model.tapped(token: token(108), scope: scope, route: route)
_ = model.open(.open(scope: scope, target: token(24), tap: token(108), value: 0.25, minimum: 0, maximum: 1, allowed: nil,
                     label: nil), liveScope: scope, route: route)
_ = model.set(0.9, liveScope: scope, route: route, edit: token(231))
check(model.result(.result(scope: scope, target: token(24), edit: token(231), status: .refused, value: nil))
      && model.adjustment?.confirmed == false && model.adjustment?.retired == true && model.adjustment?.status == .refused
      && model.adjustment?.note == "The Mac didn't take the change." && model.adjustment?.note?.contains("0.25") == false
      && model.set(0.65, liveScope: scope, route: route, edit: token(232)) == nil,
      "refused without a readback: unconfirmed, retired, and no value claimed as kept")

// A local rejection while an earlier set is still in flight must not keep "Try again" after the Mac retires it.
model.tapped(token: token(109), scope: scope, route: route)
_ = model.open(.open(scope: scope, target: token(25), tap: token(109), value: 0.25, minimum: 0, maximum: 1, allowed: nil,
                     label: nil), liveScope: scope, route: route)
_ = model.set(0.75, liveScope: scope, route: route, edit: token(233))
check(model.set(0.9, liveScope: scope, route: route, edit: token(234)) { _ in false } == nil
      && model.adjustment?.undelivered == true && model.adjustment?.pending?.value == 0.75,
      "a rejected 0.9 while 0.75 is in flight leaves the send-failure note")
check(model.result(.result(scope: scope, target: token(25), edit: token(233), status: .set, value: nil))
      && model.adjustment?.retired == true && model.adjustment?.undelivered == false
      && model.adjustment?.note == "The Mac didn't confirm the value."
      && model.set(0.9, liveScope: scope, route: route, edit: token(235)) == nil,
      "a set without a readback retires the target and replaces the send-failure note")
model.tapped(token: token(110), scope: scope, route: route)
_ = model.open(.open(scope: scope, target: token(26), tap: token(110), value: 0.25, minimum: 0, maximum: 1, allowed: nil,
                     label: nil), liveScope: scope, route: route)
_ = model.set(0.75, liveScope: scope, route: route, edit: token(236))
_ = model.set(0.9, liveScope: scope, route: route, edit: token(237)) { _ in false }
check(model.result(.result(scope: scope, target: token(26), edit: token(236), status: .refused, value: nil))
      && model.adjustment?.retired == true && model.adjustment?.undelivered == false
      && model.adjustment?.note == "The Mac didn't take the change."
      && model.set(0.9, liveScope: scope, route: route, edit: token(238)) == nil,
      "a refusal without a readback retires the target and replaces the send-failure note")

print("\(passes) passed, \(fails) failed")
exit(fails == 0 ? 0 : 1)
