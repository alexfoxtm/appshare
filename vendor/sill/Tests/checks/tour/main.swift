import Foundation
import CoreGraphics
// H2 of docs/first-run-walkthrough-plan.md: TourPolicy (iOSClient/TourPolicy.swift) on its own. The
// basics' steps and targets per layout, What's New owed apart from them, what is owed, the rule of the
// automatic tour at every boundary, memory and the tour's version (0.7: "The tour, sleeker, for 0.7"),
// runs, a rotation mid-run, the crease, the card's width and place (pinned at the Duo's four sizes and
// the iPhone SE's two, against an oracle written from the plan's words, and properties over a grid of
// screens and card heights; a phone held upright with PhonePortraitLayout's own rects), and every
// string, with what it depends on (TourFeatures) and the budget of rows and words. Compiled with the
// files as they are:
//   swiftc -O iOSClient/TourPolicy.swift iOSClient/PhonePortraitLayout.swift iOSClient/DuoPosture.swift Tests/checks/tour/main.swift -o .build/checks/tour/check
var failures = 0, checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL (line \(line)): \(what())") }
}

let L = TourLayout.landscape, P = TourLayout.portrait, F = TourLayout.phone
/// The basics upright, and sideways (every one but the laptop half's).
let all: [TourTopic] = [.touch, .bar, .settings, .laptop]
let sidewaysSteps: [TourTopic] = [.touch, .bar, .settings]

// MARK: - Steps and targets

check(TourTopic.allCases == [.touch, .bar, .settings, .laptop, .whatsNew], "the tour's order, What's New last")
check(TourTopic.touch < .bar && TourTopic.bar < .settings && TourTopic.settings < .laptop && TourTopic.laptop < .whatsNew
      && !(TourTopic.whatsNew < .touch) && !(TourTopic.laptop < .settings), "Comparable follows the order")
check(TourTopic.whatsNew.rawValue == "whatsNew" && TourTopic(rawValue: "sharing") == nil, "What's New's saved name; 0.6's clipboard and sound card gone")
check(TourPolicy.steps(L, voiceOver: false) == sidewaysSteps, "landscape: three cards")
check(TourPolicy.steps(P, voiceOver: false) == all, "portrait: four cards")
check(TourPolicy.steps(L, voiceOver: true) == [.bar, .settings], "landscape under VoiceOver: no touch")
check(TourPolicy.steps(P, voiceOver: true) == [.bar, .settings, .laptop], "portrait under VoiceOver: no touch, laptop kept")
check([L, P, F].allSatisfy { layout in [false, true].allSatisfy { !TourPolicy.steps(layout, voiceOver: $0).contains(.whatsNew) } },
      "What's New is no basic, in any layout")
check(TourPolicy.only(P) == [.laptop] && TourPolicy.only(L) == [] && TourPolicy.only(F) == [.laptop], "only(): the laptop half is upright's alone")
check([L, P, F].allSatisfy { TourPolicy.targets(.touch, $0) == [.stream] }, "touch lights the picture")
check([L, P, F].allSatisfy { TourPolicy.targets(.bar, $0) == [.strip, .menus, .desktop] }, "every bar card: the windows, Menus and Desktop")
check([L, P, F].allSatisfy { TourPolicy.targets(.settings, $0) == [.settings] && TourPolicy.targets(.whatsNew, $0) == [.settings] },
      "Settings and What's New light the Settings button")
check([L, P, F].allSatisfy { TourPolicy.targets(.laptop, $0) == [.keys, .trackpad] }, "laptop: the keys, then the trackpad")
check(TourTarget.allCases == [.stream, .apps, .strip, .menus, .desktop, .settings, .keys, .trackpad, .sessionControls],
      "the whole-Mac targets and the scoped header's Session controls anchor")
check(TourPolicy.steps(F, voiceOver: false) == all && TourPolicy.steps(F, voiceOver: true) == [.bar, .settings, .laptop],
      "a phone upright: four cards, three under VoiceOver")
check(F.upright && P.upright && !L.upright, "upright")
check(TourTopic.allCases.allSatisfy { t in t == .bar || [L, P, F].allSatisfy { !TourPolicy.targets(t, $0).contains(.menus) && !TourPolicy.targets(t, $0).contains(.desktop) } },
      "only the bar card lights Menus and Desktop")
// A phone with Larger Picture (docs/larger-picture-plan.md): no thumbnails, so the bar card lights
// Apps, Menus and Desktop in row 1; every other step, and every other layout, as before.
check(TourPolicy.targets(.bar, F, thumbnails: false) == [.apps, .menus, .desktop], "Larger Picture: the bar card lights Apps, Menus and Desktop")
check(TourPolicy.targets(.bar, F, thumbnails: true) == TourPolicy.targets(.bar, F), "the thumbnails shown is the default")
check([TourTopic.touch, .settings, .laptop, .whatsNew].allSatisfy { TourPolicy.targets($0, F, thumbnails: false) == TourPolicy.targets($0, F) },
      "Larger Picture: the other steps light what they did")
check([L, P].allSatisfy { layout in TourTopic.allCases.allSatisfy { TourPolicy.targets($0, layout, thumbnails: false) == TourPolicy.targets($0, layout) } },
      "no thumbnails changes nothing sideways or in the halves")

// MARK: - Memory and what is owed

/// A fresh install's memory as its first stream screen stores it: nothing of the basics, What's New passed
/// (its basics name what it needs).
let fresh = TourMemory(seen: [.whatsNew])
/// Nothing passed at all, What's New included.
let nothing = TourMemory()
let sideways = TourMemory(seen: Set(sidewaysSteps + [.whatsNew]))
let everything = TourMemory(seen: Set(TourTopic.allCases))
let skipped = TourMemory(seen: [.whatsNew], skipped: true)
/// A device that saw this version's basics and not What's New: an upgrader from 0.6, as stored after the upgrade.
let upgrader = TourMemory(seen: Set(all))
/// What tour version 2 (0.6) left: its five cards' names ("sharing" a name this build does not know), its
/// sideways four, or Skip. What version 1 (0.5, 0.5.1) left: no version stored.
let v2Done = TourMemory(names: ["touch", "bar", "sharing", "settings", "laptop"], skipped: false)
let v2Sideways = TourMemory(names: ["touch", "bar", "sharing", "settings"], skipped: false)
let v2Skipped = TourMemory(names: ["touch"], skipped: true)
let v1Done = TourMemory(seen: [.touch, .bar, .settings, .laptop])
let v1Skipped = TourMemory(seen: [.touch], skipped: true)
check(v2Done.seen == Set(all) && v2Sideways.seen == Set(sidewaysSteps), "0.6's names read: sharing ignored")
check(sideways.seen == [.touch, .bar, .settings, .whatsNew], "a tour taken sideways: its three steps, What's New passed")
check(TourPolicy.owed(L, voiceOver: false, fresh) == sidewaysSteps, "fresh, landscape: the basics alone")
check(TourPolicy.owed(P, voiceOver: false, fresh) == all, "fresh, portrait")
check(TourPolicy.owed(L, voiceOver: false, nothing) == sidewaysSteps + [.whatsNew] && TourPolicy.owed(P, voiceOver: false, nothing) == all + [.whatsNew],
      "nothing passed: the basics, then What's New")
check(TourPolicy.owed(P, voiceOver: false, sideways) == [.laptop], "a tour taken sideways leaves laptop owed")
check(TourPolicy.owed(L, voiceOver: false, sideways) == [], "nothing new sideways after it")
check(TourPolicy.owed(P, voiceOver: false, everything) == [] && TourPolicy.owed(L, voiceOver: false, everything) == [], "all seen")
check(TourPolicy.owed(P, voiceOver: false, skipped) == [] && TourPolicy.owed(L, voiceOver: true, skipped) == [], "skipped, What's New passed: nothing, ever")
check([L, P, F].allSatisfy { TourPolicy.owed($0, voiceOver: false, upgrader) == [.whatsNew] && TourPolicy.owed($0, voiceOver: true, upgrader) == [.whatsNew] },
      "an upgrader: What's New alone, in every layout, under VoiceOver too")
check(TourPolicy.owed(P, voiceOver: false, TourMemory(seen: [.touch], skipped: true)) == [.whatsNew]
      && TourPolicy.owed(L, voiceOver: true, TourMemory(skipped: true)) == [.whatsNew],
      "the basics skipped: What's New still owed, once")
check(TourPolicy.owed(P, voiceOver: false, TourMemory(seen: Set(sidewaysSteps))) == [.laptop, .whatsNew], "the sideways basics seen: laptop, then What's New")
check(TourPolicy.owed(L, voiceOver: false, TourMemory(seen: [.touch, .whatsNew])) == [.bar, .settings], "a session that ended after touch")
check(TourPolicy.owed(P, voiceOver: true, fresh) == [.bar, .settings, .laptop], "VoiceOver: touch not owed here")
check(TourPolicy.owed(L, voiceOver: false, TourMemory(seen: [.bar, .settings, .whatsNew])) == [.touch], "touch stays owed after a VoiceOver tour")
check(TourMemory(names: ["touch", "settings", "gestures", "sharing", ""], skipped: false) == TourMemory(seen: [.touch, .settings]), "unknown names ignored")
check(TourMemory(names: ["whatsNew", "laptop"], skipped: false) == TourMemory(seen: [.whatsNew, .laptop]), "whatsNew is a name this build knows")
check(TourMemory(seen: [.laptop, .whatsNew, .touch, .settings]).names == ["touch", "settings", "laptop", "whatsNew"], "saved in the tour's order")
check(TourMemory(names: [], skipped: true).skipped && TourMemory(names: [], skipped: true).seen.isEmpty, "skipped read back")
check(TourPolicy.passed(.bar, fresh) == TourMemory(seen: [.bar, .whatsNew]), "Next saves the step it leaves")
check(TourPolicy.passed(.bar, TourMemory(seen: [.bar])) == TourMemory(seen: [.bar]), "passing again changes nothing")
check(TourPolicy.passed(.whatsNew, upgrader) == everything, "Done on What's New saves it")
check(TourPolicy.passed(.laptop, sideways) == everything, "the upright card completes it")
check(TourPolicy.skipped(sideways) == TourMemory(seen: sideways.seen, skipped: true), "Skip keeps what was seen")
check(!TourPolicy.skipped(fresh).seen.contains(.touch) && TourPolicy.skipped(fresh).skipped, "Skip saves no step")
// Skip in the automatic tour turns the basics off, and passes What's New when its run held it; in Take the
// Tour it only closes the run.
let automaticRun = TourRun(steps: sidewaysSteps, at: .touch, replay: false)
let replayRun = TourRun(steps: sidewaysSteps, at: .touch, replay: true)
check(TourPolicy.skip(automaticRun, fresh) == TourMemory(seen: [.whatsNew], skipped: true), "Skip in the automatic tour: off for good")
check(TourPolicy.skip(automaticRun, sideways) == TourMemory(seen: sideways.seen, skipped: true), "…keeping what was seen")
check(TourPolicy.skip(TourRun(steps: sidewaysSteps + [.whatsNew], at: .bar, passed: [.touch], replay: false), TourMemory(seen: [.touch]))
      == TourMemory(seen: [.touch, .whatsNew], skipped: true), "Skip in a run with What's New: the basics off, What's New passed (no card alone next time)")
check(TourPolicy.skip(automaticRun, nothing) == TourMemory(skipped: true) && TourPolicy.owed(L, voiceOver: false, TourPolicy.skip(automaticRun, nothing)) == [.whatsNew],
      "Skip in a run without What's New leaves it owed")
check(TourPolicy.skip(replayRun, sideways) == sideways, "Skip in Take the Tour: nothing saved, the tour not turned off")
check(TourPolicy.owed(P, voiceOver: false, TourPolicy.skip(replayRun, sideways)) == [.laptop], "after Take the Tour's Skip the upright card is still owed")
check(TourPolicy.skip(TourRun(steps: all, at: .bar, passed: [.touch], replay: true), fresh) == fresh, "a replay upright, the same")
check(TourPolicy.skip(TourPolicy.whatsNewRun, upgrader) == upgrader, "What's New from Settings: nothing saved by a Skip")
let sidewaysUpgrade = TourMemory(seen: Set(sidewaysSteps))
check(TourPolicy.owed(P, voiceOver: false, TourPolicy.skip(TourPolicy.run(owed: [.whatsNew])!, sidewaysUpgrade)) == [.laptop],
      "dismissing What's New alone preserves the pending upright basic")

// MARK: - The rule

func moment(now: Double, picture: Double? = 10, layoutAt: Double = 5, decided: Bool = false, activity: Double? = nil,
            down: Int = 0, busy: Bool = false, offered: Bool = false, voiceOver: Bool = false, enabled: Bool = true) -> TourMoment {
    TourMoment(now: now, pictureAt: picture, layoutAt: layoutAt, decided: decided, lastActivityAt: activity,
               touchesDown: down, busy: busy, offered: offered, voiceOver: voiceOver, enabled: enabled)
}
func decide(_ m: TourMoment, _ layout: TourLayout = L, _ memory: TourMemory = fresh) -> TourDecision {
    TourPolicy.automatic(m, layout, memory)
}
check(TourPolicy.beat == 1.0, "the beat is a second")
check(decide(moment(now: 20, enabled: false)) == .pass(.nothingOwed), "Debug without -SillTourState: never")
check(decide(moment(now: 20, offered: true)) == .pass(.nothingOwed), "one decision per session and layout")
check(decide(moment(now: 20, picture: nil)) == .wait(until: nil), "no picture yet: wait for it")
check(decide(moment(now: 10)) == .wait(until: 11), "at the picture: wait a beat")
check(decide(moment(now: 10.99)) == .wait(until: 11), "0.99 s into the beat: still waiting")
check(decide(moment(now: 11.0)) == .show(sidewaysSteps), "1.0 s: the tour")
check(decide(moment(now: 11.0), P) == .show(all), "portrait: all four")
check(decide(moment(now: 30)) == .show(sidewaysSteps), "a late look at a quiet session still shows it")
check(decide(moment(now: 11, activity: 9.99)) == .show(sidewaysSteps), "a touch before the picture does not count")
check(decide(moment(now: 11, activity: 10)) == .pass(.used), "a touch at the picture counts")
check(decide(moment(now: 10.5, activity: 10.4)) == .pass(.used), "used during the beat: not this session, at once")
check(decide(moment(now: 11, down: 1)) == .pass(.busy), "a touch still down")
check(decide(moment(now: 10.5, down: 1)) == .wait(until: 11), "a touch down is judged at the decision, not before")
check(decide(moment(now: 11, busy: true)) == .pass(.busy), "something open")
check(decide(moment(now: 11), L, sideways) == .pass(.nothingOwed), "seen: nothing owed")
check(decide(moment(now: 11), L, skipped) == .pass(.nothingOwed), "skipped: nothing owed")
check(decide(moment(now: 11), L, skipped) == decide(moment(now: 11, enabled: false), L, fresh), "skipped as good as off")
check(decide(moment(now: 11), P, sideways) == .show([.laptop]), "a later session upright: the laptop card")
check(decide(moment(now: 11, voiceOver: true)) == .show([.bar, .settings]), "VoiceOver: without touch")
check(decide(moment(now: 11, voiceOver: true), L, TourMemory(seen: [.bar, .settings, .whatsNew])) == .pass(.nothingOwed), "VoiceOver: touch never owed there")
// What's New: at the picture, a beat later, untouched, as the basics; owed until passed; never at a turn.
check(decide(moment(now: 11), L, upgrader) == .show([.whatsNew]) && decide(moment(now: 11), P, upgrader) == .show([.whatsNew])
      && decide(moment(now: 11), F, upgrader) == .show([.whatsNew]), "an upgrader: What's New alone, a beat after the picture")
check(decide(moment(now: 10.5), L, upgrader) == .wait(until: 11), "…and not before the beat")
check(decide(moment(now: 11, activity: 10.2), L, upgrader) == .pass(.used), "…nor once something was touched: it waits for the next session")
check(decide(moment(now: 11, voiceOver: true), L, upgrader) == .show([.whatsNew]), "…under VoiceOver too")
check(decide(moment(now: 11), P, TourMemory(seen: Set(sidewaysSteps))) == .show([.laptop, .whatsNew]), "the laptop card, then What's New")
check(decide(moment(now: 11), L, nothing) == .show(sidewaysSteps + [.whatsNew]), "nothing passed: the basics, What's New last")
check(decide(moment(now: 40, layoutAt: 39, decided: true), P, upgrader) == .pass(.nothingOwed), "a turn never offers What's New")
check(decide(moment(now: 40, layoutAt: 39, decided: true), P, TourMemory(seen: Set(sidewaysSteps))) == .show([.laptop]),
      "a turn upright with What's New owed: the laptop card alone")
check(decide(moment(now: 11), L, TourMemory(seen: [.touch], skipped: true)) == .show([.whatsNew]), "the basics skipped: What's New all the same, once")
// A rotation during the beat starts it again, with every step owed in the new layout.
check(decide(moment(now: 11, layoutAt: 10.6), P) == .wait(until: 11.6), "turned in the beat: a beat from the turn")
check(decide(moment(now: 11.6, layoutAt: 10.6), P) == .show(all), "then all four")
check(decide(moment(now: 11.6, layoutAt: 10.6, activity: 10.3), P) == .show(all), "a touch before the turn does not count")
check(decide(moment(now: 11.6, layoutAt: 10.6, activity: 10.6), P) == .pass(.used), "a touch at the turn does")
// After the picture's decision a turn offers only what its layout has alone, from the turn.
check(decide(moment(now: 40, layoutAt: 39, decided: true), P) == .show([.laptop]), "a turn upright: laptop alone")
check(decide(moment(now: 39.5, layoutAt: 39, decided: true), P) == .wait(until: 40), "a beat from the turn")
check(decide(moment(now: 40, layoutAt: 39, decided: true, activity: 38.9), P) == .show([.laptop]), "work before the turn does not count")
check(decide(moment(now: 40, layoutAt: 39, decided: true, activity: 39.2), P) == .pass(.used), "a touch after the turn does")
check(decide(moment(now: 40, layoutAt: 39, decided: true), L) == .pass(.nothingOwed), "a turn sideways offers nothing new")
check(decide(moment(now: 40, layoutAt: 39, decided: true), P, sideways) == .show([.laptop]), "the upright card after a tour sideways")
check(decide(moment(now: 40, layoutAt: 39, decided: true), P, everything) == .pass(.nothingOwed), "laptop seen: nothing")
check(decide(moment(now: 40, layoutAt: 39, decided: true, down: 2), P) == .pass(.busy), "a turn with fingers down")
check(decide(moment(now: 40, layoutAt: 39, decided: true, busy: true), P) == .pass(.busy), "a turn with the keyboard up")
check(decide(moment(now: 40, layoutAt: 39, decided: true, offered: true), P) == .pass(.nothingOwed), "each layout once")
check(decide(moment(now: 40, layoutAt: 39, decided: true, voiceOver: true), P) == .show([.laptop]), "the keys card under VoiceOver")
// A session that went on with an earlier one's decision (the automatic reconnect's): nothing at its
// picture in a layout that one decided in; in another, only what that layout has alone, a beat
// after this session's picture, not after its screen came (layoutAt 5, the picture at 10).
check(decide(moment(now: 11, decided: true, offered: true), L) == .pass(.nothingOwed), "a reconnect sideways after a decision there: nothing")
check(decide(moment(now: 10.5, decided: true), P) == .wait(until: 11), "a reconnect upright: a beat from its picture")
check(decide(moment(now: 11, decided: true), P) == .show([.laptop]), "then the laptop card alone")
check(decide(moment(now: 11, decided: true, activity: 7), P) == .show([.laptop]), "a touch before its picture does not count")
check(decide(moment(now: 11, decided: true, activity: 10.2), P) == .pass(.used), "a touch after it does")
check(decide(moment(now: 11, decided: true), L) == .pass(.nothingOwed), "a reconnect sideways: nothing new")
check(decide(moment(now: 11, decided: true), L, upgrader) == .pass(.nothingOwed), "a reconnect: What's New waits for a session the person starts")
// A phone held upright follows the same rule as the halves.
check(decide(moment(now: 11), F) == .show(all), "a phone upright: all four")
check(decide(moment(now: 40, layoutAt: 39, decided: true), F) == .show([.laptop]), "a turn upright on a phone: laptop alone")
check(decide(moment(now: 40, layoutAt: 39, decided: true), F, sideways) == .show([.laptop]), "the upright card on a phone after a tour sideways")
check(decide(moment(now: 11), F, everything) == .pass(.nothingOwed), "a phone: all seen")

// MARK: - AppShare's tour preferences

/// TourStore's reading of what is saved, as a pair to compare.
func upgrade(_ m: TourMemory, _ v: Int?) -> (memory: TourMemory, write: Bool) { TourPolicy.upgraded(m, savedVersion: v) }
/// Read anew and this version to be written with it.
func became(_ r: (memory: TourMemory, write: Bool), _ m: TourMemory) -> Bool { r.memory == m && r.write }
/// Kept as it was, nothing written.
func kept(_ r: (memory: TourMemory, write: Bool), _ m: TourMemory) -> Bool { r.memory == m && !r.write }
check(TourPolicy.version == 3, "the tour's version is 3")
check(became(upgrade(nothing, nil), fresh), "a fresh install: the basics owed, What's New passed, the version written")
check(became(upgrade(v1Done, nil), v1Done), "unversioned Done keeps the basics")
check(became(upgrade(v1Skipped, nil), v1Skipped) && became(upgrade(TourMemory(skipped: true), nil), TourMemory(skipped: true)),
      "unversioned Skip remains set")
check(became(upgrade(everything, nil), upgrader), "unversioned memory acknowledges the basics and owes What's New")
for v in [1, 0, -3, Int.min] {
    check(became(upgrade(v1Done, v), v1Done) && became(upgrade(skipped, v), TourMemory(skipped: true)) && became(upgrade(nothing, v), nothing),
          "an explicit older version \(v): keep progress and show What's New")
}
check(became(upgrade(v2Done, 2), upgrader), "0.6's Done: the basics kept, What's New owed, the version written")
check(became(upgrade(v2Sideways, 2), TourMemory(seen: Set(sidewaysSteps))), "0.6's tour taken sideways: kept, laptop and What's New owed")
check(became(upgrade(v2Skipped, 2), TourMemory(seen: [.touch], skipped: true)), "0.6's Skip: kept skipped, What's New owed")
check(became(upgrade(nothing, 2), nothing), "0.6's nothing passed: the basics and What's New")
check(became(upgrade(everything, 2), upgrader), "a version-2 memory that names What's New: What's New owed again")
check(kept(upgrade(everything, 3), everything), "this version's Done: kept, nothing written")
check(kept(upgrade(skipped, 3), skipped) && kept(upgrade(upgrader, 3), upgrader) && kept(upgrade(fresh, 3), fresh) && kept(upgrade(nothing, 3), nothing),
      "this version's, part seen: kept")
for v in [4, 5, Int.max] {
    check(kept(upgrade(everything, v), everything) && kept(upgrade(skipped, v), skipped) && kept(upgrade(upgrader, v), upgrader)
          && kept(upgrade(fresh, v), fresh), "a later version \(v) (a downgrade back to this build): kept, the version never lowered")
}
// Idempotent: SwiftUI makes a TourStore at every StreamScreen init, and each reads what the first wrote.
for (m, v) in [(v1Done, nil), (skipped, 1), (nothing, nil), (everything, 0), (v2Done, 2), (v2Skipped, 2), (v2Sideways, 2)] as [(TourMemory, Int?)] {
    let first = upgrade(m, v)
    check(first.write && kept(upgrade(first.memory, TourPolicy.version), first.memory), "upgraded once, then read back at version 3: as it was, nothing written")
}
// After the upgrade a fresh install gets the basics, and existing devices get What's New and any unseen basics.
check(decide(moment(now: 11), L, upgrade(nothing, nil).memory) == .show(sidewaysSteps) && decide(moment(now: 11), P, upgrade(nothing, nil).memory) == .show(all),
      "a fresh install: the basics")
check(decide(moment(now: 11), L, upgrade(v1Done, nil).memory) == .show([.whatsNew])
      && decide(moment(now: 11), F, upgrade(v1Done, nil).memory) == .show([.whatsNew]), "unversioned completion owes What's New alone")
for layout in [L, P, F] {
    check(decide(moment(now: 11), layout, upgrade(v2Done, 2).memory) == .show([.whatsNew]), "0.6's Done, \(layout): What's New alone")
    check(decide(moment(now: 11), layout, upgrade(v2Skipped, 2).memory) == .show([.whatsNew]), "0.6's Skip, \(layout): What's New alone")
    check(decide(moment(now: 11, voiceOver: true), layout, upgrade(v2Done, 2).memory) == .show([.whatsNew]), "…under VoiceOver too")
}
check(decide(moment(now: 11), L, upgrade(v2Sideways, 2).memory) == .show([.whatsNew]) && decide(moment(now: 11), P, upgrade(v2Sideways, 2).memory) == .show([.laptop, .whatsNew]),
      "0.6's sideways tour: What's New, upright the laptop card first")
check(decide(moment(now: 11), P, upgrade(everything, 3).memory) == .pass(.nothingOwed) && decide(moment(now: 11), L, upgrade(skipped, 3).memory) == .pass(.nothingOwed),
      "a version-3 Done or Skip: nothing owed")
check(decide(moment(now: 11), L, TourPolicy.passed(.whatsNew, upgrade(v2Done, 2).memory)) == .pass(.nothingOwed), "What's New passed: never again")

// Exercise the same defaults keys and save path used by StreamScreen in a disposable suite.
do {
    let suite = "AppShare.tour.check.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set("saved", forKey: "SillTourState")
    preferences.set(["sharing"], forKey: "Sill.tourSeen")
    let first = TourStore(defaults: preferences)
    let otherWindow = TourStore(defaults: preferences)
    check(first.memory == nothing && preferences.integer(forKey: "Sill.tourVersion") == 3,
          "a retired sharing card still marks an existing unversioned install")
    let stale = otherWindow.memory
    first.save(TourPolicy.passed(.touch, first.memory))
    otherWindow.save(TourPolicy.passed(.whatsNew, stale))
    check(TourStore(defaults: preferences).memory == TourMemory(seen: [.touch, .whatsNew]),
          "defaults reopen with both windows' progress")

    preferences.set(["laterCard"], forKey: "Sill.tourSeen")
    preferences.set(true, forKey: "Sill.tourSkipped")
    preferences.set(4, forKey: "Sill.tourVersion")
    let downgraded = TourStore(defaults: preferences)
    downgraded.save(TourPolicy.passed(.bar, downgraded.memory))
    check(!downgraded.writes && preferences.stringArray(forKey: "Sill.tourSeen") == ["laterCard"]
          && preferences.bool(forKey: "Sill.tourSkipped") && preferences.integer(forKey: "Sill.tourVersion") == 4,
          "even manual replay in a downgrade leaves future preferences intact")
}

// MARK: - Sessions

let decidedHere = TourSession(decided: true, offered: [L], running: false)
check(TourPolicy.nextSession(after: decidedHere, reconnected: true) == decidedHere, "the reconnect goes on with the last decision")
check(TourPolicy.nextSession(after: TourSession(decided: true, offered: [L, P], running: false), reconnected: true)
      == TourSession(decided: true, offered: [L, P], running: false), "…in every layout it had")
check(TourPolicy.nextSession(after: decidedHere, reconnected: false) == TourSession(), "a session the person starts decides afresh")
check(TourPolicy.nextSession(after: TourSession(decided: true, offered: [L], running: true), reconnected: true) == TourSession(),
      "a run cut short comes back at the reconnect's picture")
check(TourPolicy.nextSession(after: TourSession(decided: false, offered: [], running: false), reconnected: true) == TourSession(),
      "a session lost before its decision: the next one decides")
check(TourPolicy.nextSession(after: TourSession(), reconnected: false) == TourSession() && TourSession() == TourSession(decided: false, offered: [], running: false),
      "a first session")
// Two reconnects in a row, the middle one lost before its picture: the first decision still holds.
let middle = TourPolicy.nextSession(after: decidedHere, reconnected: true)
check(TourPolicy.nextSession(after: middle, reconnected: true) == decidedHere, "a decision survives a reconnect that never showed a picture")

// MARK: - Runs

let replayL = TourPolicy.replay(L, voiceOver: false)!
check(replayL == TourRun(steps: sidewaysSteps, at: .touch, replay: true), "Take the Tour sideways: the basics")
check(TourPolicy.replay(P, voiceOver: false, from: .settings) == TourRun(steps: all, at: .settings, replay: true), "-SillTour settings upright")
check(TourPolicy.replay(L, voiceOver: false, from: .laptop)?.at == .touch, "a step the layout lacks starts at the first")
check(TourPolicy.replay(L, voiceOver: true, from: .touch)?.at == .bar, "under VoiceOver touch is not there")
check(TourPolicy.replay(P, voiceOver: true)?.steps == [.bar, .settings, .laptop], "Take the Tour under VoiceOver")
check([L, P, F].allSatisfy { !(TourPolicy.replay($0, voiceOver: false)!.steps.contains(.whatsNew)) }, "Take the Tour never shows What's New")
let whatsNewRun = TourPolicy.whatsNewRun
check(whatsNewRun == TourRun(steps: [.whatsNew], at: .whatsNew, replay: true) && whatsNewRun.isLast && whatsNewRun.firstOfRun && whatsNewRun.count == 1,
      "Settings › What's New: its one card")
check([L, P, F].allSatisfy { layout in [false, true].allSatisfy { TourPolicy.replay(layout, voiceOver: $0, from: .whatsNew) == whatsNewRun } },
      "-SillTour whatsNew: What's New's run in every layout")
check(TourPolicy.next(whatsNewRun) == nil, "Done ends What's New")
check(TourPolicy.run(owed: []) == nil, "nothing owed: no run")
check(TourPolicy.run(owed: [.settings]) == TourRun(steps: [.settings], at: .settings, replay: false), "one card owed")
check(TourPolicy.run(owed: [.whatsNew]) == TourRun(steps: [.whatsNew], at: .whatsNew, replay: false), "an upgrader's run: What's New alone")
let r2 = TourPolicy.next(replayL)!
check(r2.at == .bar && r2.passed == [.touch] && r2.index == 1 && r2.count == 3, "Next: the second card")
let r3 = TourPolicy.next(r2)!
check(r3.at == .settings && r3.isLast && r3.passed == [.touch, .bar], "the last card")
check(TourPolicy.next(r3) == nil, "Done ends it")
check(!replayL.isLast && replayL.firstOfRun && !r2.firstOfRun, "first and last")
let withNew = TourPolicy.run(owed: sidewaysSteps + [.whatsNew])!
check(TourPolicy.next(TourPolicy.next(TourPolicy.next(withNew)!)!)!.at == .whatsNew && TourPolicy.next(TourPolicy.next(TourPolicy.next(withNew)!)!)!.isLast,
      "a run with What's New: it comes last")
// A session that ends mid-tour: steps passed stay passed; the next session starts at the first owed.
var memory = fresh
var walk = TourPolicy.run(owed: TourPolicy.owed(L, voiceOver: false, memory))!
memory = TourPolicy.passed(walk.at, memory); walk = TourPolicy.next(walk)!
check(walk.at == .bar && memory.seen == [.touch, .whatsNew], "one passed, the Mac quits at the second")
check(TourPolicy.run(owed: TourPolicy.owed(L, voiceOver: false, memory)) == TourRun(steps: [.bar, .settings], at: .bar, replay: false),
      "the next session: the bar, then settings")
check(TourPolicy.run(owed: TourPolicy.owed(P, voiceOver: false, memory))?.steps == [.bar, .settings, .laptop], "or upright: then laptop")
memory = TourPolicy.passed(walk.at, memory); walk = TourPolicy.next(walk)!
check(walk.at == .settings && memory.seen == [.touch, .bar, .whatsNew], "two passed, the Mac quits at the third")
check(TourPolicy.run(owed: TourPolicy.owed(L, voiceOver: false, memory)) == TourRun(steps: [.settings], at: .settings, replay: false), "the next session: settings alone")

// A rotation mid-run: every step both ways, with and without VoiceOver, replay and automatic.
func run(_ steps: [TourTopic], at: TourTopic, passed: Set<TourTopic> = [], replay: Bool = false) -> TourRun {
    TourRun(steps: steps, at: at, passed: passed, replay: replay)
}
let autoL = run(sidewaysSteps, at: .touch)
check(TourPolicy.carry(autoL, to: P, voiceOver: false, memory: fresh) == run(all, at: .touch), "touch, landscape → portrait: 1 of 4")
check(TourPolicy.carry(run(sidewaysSteps, at: .bar, passed: [.touch]), to: P, voiceOver: false, memory: TourMemory(seen: [.touch, .whatsNew]))
      == run(all, at: .bar, passed: [.touch]), "bar → portrait: 2 of 4, the count goes on")
check(TourPolicy.carry(run(sidewaysSteps, at: .settings, passed: [.touch, .bar]), to: P, voiceOver: false, memory: TourMemory(seen: [.touch, .bar, .whatsNew]))
      == run(all, at: .settings, passed: [.touch, .bar]), "settings → portrait: 3 of 4, laptop after it")
check(TourPolicy.carry(run(all, at: .touch), to: L, voiceOver: false, memory: fresh) == run(sidewaysSteps, at: .touch), "touch, portrait → landscape")
check(TourPolicy.carry(run(all, at: .bar, passed: [.touch]), to: L, voiceOver: false, memory: TourMemory(seen: [.touch, .whatsNew]))
      == run(sidewaysSteps, at: .bar, passed: [.touch]), "bar, portrait → landscape")
check(TourPolicy.carry(run(all, at: .settings, passed: [.touch, .bar]), to: L, voiceOver: false, memory: TourMemory(seen: [.touch, .bar, .whatsNew]))
      == run(sidewaysSteps, at: .settings, passed: [.touch, .bar]), "settings, portrait → landscape: now the last")
check(TourPolicy.carry(run(all, at: .laptop, passed: [.touch, .bar, .settings]), to: L, voiceOver: false, memory: sideways) == nil,
      "laptop turned sideways: nothing left, the tour ends")
check(TourPolicy.carry(run([.laptop], at: .laptop), to: L, voiceOver: false, memory: fresh) == nil,
      "the turn's laptop card turned back: ends, nothing owed there counts after it")
check(TourPolicy.carry(run(all, at: .laptop, replay: true), to: L, voiceOver: false, memory: fresh) == nil,
      "-SillTour laptop turned sideways: nothing after laptop, it ends (not back to touch)")
check(TourPolicy.carry(run([.settings, .laptop], at: .settings), to: L, voiceOver: false, memory: TourMemory(seen: [.touch, .bar, .whatsNew]))
      == run([.settings], at: .settings), "an owed run sideways keeps only what is owed there")
check(TourPolicy.carry(run(sidewaysSteps, at: .bar, passed: [.touch], replay: true), to: P, voiceOver: false, memory: everything)
      == run(all, at: .bar, passed: [.touch], replay: true), "Take the Tour: every step of the new layout, whatever was seen")
check(TourPolicy.carry(run(sidewaysSteps, at: .touch), to: L, voiceOver: true, memory: fresh) == run([.bar, .settings], at: .bar),
      "VoiceOver on during touch: on to the next step, bar")
check(TourPolicy.carry(run([.bar, .settings, .laptop], at: .laptop, passed: [.bar, .settings]), to: L, voiceOver: true,
                       memory: TourMemory(seen: [.bar, .settings, .whatsNew])) == nil,
      "VoiceOver, laptop turned sideways: ends")
check(TourPolicy.carry(run([.bar, .settings], at: .bar, replay: true), to: P, voiceOver: true, memory: fresh) == run([.bar, .settings, .laptop], at: .bar, replay: true),
      "VoiceOver replay turned upright")
// What's New keeps its place: last in the run that holds it, alone in Settings' and an upgrader's.
check(TourPolicy.carry(run(sidewaysSteps + [.whatsNew], at: .bar, passed: [.touch]), to: P, voiceOver: false, memory: TourMemory(seen: [.touch]))
      == run(all + [.whatsNew], at: .bar, passed: [.touch]), "a run with What's New turned upright: the laptop card before it")
check(TourPolicy.carry(run([.laptop, .whatsNew], at: .laptop), to: L, voiceOver: false, memory: TourMemory(seen: Set(sidewaysSteps)))
      == run([.whatsNew], at: .whatsNew), "the laptop card turned sideways: on to What's New")
check(TourPolicy.carry(run(all + [.whatsNew], at: .whatsNew, passed: Set(all)), to: L, voiceOver: false, memory: TourMemory(seen: Set(all)))
      == run(sidewaysSteps + [.whatsNew], at: .whatsNew, passed: Set(all)), "What's New on screen turned sideways: it stays")
for layout in [L, P, F] {
    for voiceOver in [false, true] {
        check(TourPolicy.carry(whatsNewRun, to: layout, voiceOver: voiceOver, memory: everything) == whatsNewRun, "Settings' What's New turned: alone still")
        check(TourPolicy.carry(run([.whatsNew], at: .whatsNew), to: layout, voiceOver: voiceOver, memory: upgrader) == run([.whatsNew], at: .whatsNew),
              "an upgrader's What's New turned: alone still")
        check(TourPolicy.carry(TourPolicy.replay(layout, voiceOver: voiceOver)!, to: layout == L ? P : L, voiceOver: voiceOver, memory: nothing)?.steps.contains(.whatsNew) == false,
              "Take the Tour never gains What's New on a turn")
    }
}
for (layout, other) in [(L, P), (P, L), (L, F), (F, L)] {
    for voiceOver in [false, true] {
        for step in TourPolicy.steps(layout, voiceOver: voiceOver) {
            let before = TourPolicy.replay(layout, voiceOver: voiceOver, from: step)!
            let after = TourPolicy.carry(before, to: other, voiceOver: voiceOver, memory: fresh)
            if TourPolicy.steps(other, voiceOver: voiceOver).contains(step) {
                check(after?.at == step && after?.steps == TourPolicy.steps(other, voiceOver: voiceOver), "\(step) keeps its card turning \(layout.rawValue) → \(other.rawValue)")
            } else {
                check(after == nil, "\(step) turning \(layout.rawValue) → \(other.rawValue) ends")
            }
            let same = TourPolicy.carry(before, to: layout, voiceOver: voiceOver, memory: fresh)
            check(same == before, "a resize that keeps the layout changes nothing (\(step))")
        }
    }
}

// MARK: - The crease, the width, the cutout

func topHalf(_ size: CGSize) -> Bool {       // ConnectLayout.topHalf (AddMacCard.swift), copied
    size.height > size.width && size.width >= 600 && size.width < 740 && size.height < 1100
}
let creaseSizes: [CGSize] = [CGSize(width: 710, height: 1000), CGSize(width: 1000, height: 710), CGSize(width: 500, height: 710),
                             CGSize(width: 710, height: 500), CGSize(width: 744, height: 1133), CGSize(width: 600, height: 1000),
                             CGSize(width: 599, height: 1000), CGSize(width: 739, height: 1099), CGSize(width: 740, height: 1000),
                             CGSize(width: 710, height: 1100), CGSize(width: 700, height: 700), CGSize(width: 650, height: 900),
                             CGSize(width: 375, height: 667), CGSize(width: 667, height: 375), CGSize(width: 1032, height: 1376),
                             CGSize(width: 1376, height: 1032), CGSize(width: 440, height: 894), CGSize(width: 832, height: 440),
                             CGSize(width: 710, height: 999), CGSize(width: 620, height: 640)]
for s in creaseSizes {
    check((TourPolicy.crease(s) != nil) == topHalf(s), "crease at \(s) as ConnectLayout.topHalf")
    if let c = TourPolicy.crease(s) { check(c == (s.height / 2).rounded(), "the crease is the portrait split at \(s)") }
}
check(TourPolicy.crease(CGSize(width: 710, height: 1000)) == 500, "the Duo's crease at 500")
func width(_ w: CGFloat, _ h: CGFloat, _ layout: TourLayout, ax: Bool = false) -> CGFloat {
    TourPolicy.width(screen: CGSize(width: w, height: h), layout: layout, accessibilityText: ax)
}
check(width(1000, 710, L) == 360 && width(710, 1000, P) == 360 && width(500, 710, P) == 360, "360 at the Duo's inner sizes and outer upright")
check(width(710, 500, L) == 480, "480 on the Duo's outer display sideways")
check(width(667, 375, L) == 480 && width(832, 440, L) == 480, "480 on a phone sideways")
check(width(375, 667, P) == 343 && width(440, 894, P) == 360, "the phone upright: the screen less 32 at most")
check(width(1376, 1032, L) == 360 && width(1032, 1376, P) == 360, "iPad: 360")
check(width(1000, 710, L, ax: true) == 560 && width(710, 500, L, ax: true) == 560, "560 at accessibility sizes")
check(width(500, 710, P, ax: true) == 468 && width(375, 667, P, ax: true) == 343, "never more than the screen less 32")
check(width(740, 519, L) == 480 && width(740, 520, L) == 360, "short means under 520 pt tall")
check(width(519, 740, P) == 360, "an upright short screen is not held sideways")
check(TourPolicy.cutout([CGRect(x: 100, y: 10, width: 50, height: 60), CGRect(x: 170, y: 20, width: 30, height: 30)], screen: CGSize(width: 1000, height: 710))
      == CGRect(x: 96, y: 6, width: 108, height: 68), "the union, 4 pt larger all round")
check(TourPolicy.cutout([CGRect(x: 1, y: 1, width: 50, height: 50)], screen: CGSize(width: 1000, height: 710)) == CGRect(x: 0, y: 0, width: 55, height: 55),
      "clipped to the screen")
check(TourPolicy.cutout([], screen: CGSize(width: 10, height: 10)) == nil && TourPolicy.cutout([.null], screen: CGSize(width: 10, height: 10)) == nil, "no targets, no cutout")
check(TourPolicy.radius(.touch) == 16 && TourPolicy.radius(.bar) == 20 && TourPolicy.radius(.settings) == 20 && TourPolicy.radius(.laptop) == 20
      && TourPolicy.radius(.whatsNew) == 20, "radii")

// MARK: - The layouts' targets, as the stream screen reports them (BarMetrics, PortraitMetrics)

struct Screen {
    let size: CGSize
    let layout: TourLayout
    let stream: CGRect
    let targets: [TourTarget: CGRect]
    /// Larger Picture: the picture's room, and no thumbnails.
    var room: CGRect? = nil
    var thumbnails = true
    func union(_ topic: TourTopic) -> CGRect? {
        let rects = TourPolicy.targets(topic, layout, thumbnails: thumbnails).compactMap { targets[$0] }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }
}
/// The stream screen at a size: DuoLayout's choice and the frames each target reports. The strip is
/// reported as its thumbnails' band with their halo (5 pt) above and badge (6 pt) below. `menus`:
/// the Mac sent menus, and the Menus button sits between the strip and Aa, one button and one gap
/// taken from the strip (TopBar, the halves' window bar), where it reports itself. Desktop is the
/// button before Settings in every bar (sideways Aa and Keyboard before it, in the halves Aa).
func model(_ w: CGFloat, _ h: CGFloat, menus: Bool = false) -> Screen {
    let size = CGSize(width: w, height: h)
    if h > w && w < 600 || !(w > h) {
        let regular = !(h > w && w < 600)
        let half = (h / 2).rounded()
        let (padTop, padSide, padBottom, gap, barH, bw, bh, thumbPad, capH, split): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Bool) =
            regular ? (12, 14, 22, 10, 78, 64, 58, 10, 48, false) : (10, 14, 16, 10, 62, 56, 50, 6, 44, true)
        let barY = half + padTop
        let settingsX = w - padSide - bw
        let desktopX = settingsX - (12 + bw)
        let aaX = settingsX - 2 * (12 + bw)
        let menusX = aaX - 12 - bw
        let stripX = padSide + bw + 12
        let by = barY + (barH - bh) / 2
        let keysY = barY + barH + gap
        let keysH = split ? capH * 2 + 8 : capH
        let padY = keysY + keysH + gap
        var targets: [TourTarget: CGRect] = [
            .stream: CGRect(x: 8, y: 8, width: w - 16, height: half - 16),
            .strip: CGRect(x: stripX, y: barY + thumbPad - 5, width: (menus ? menusX : aaX) - 12 - stripX, height: barH - (thumbPad - 5) - (thumbPad - 6)),
            .desktop: CGRect(x: desktopX, y: by, width: bw, height: bh),
            .settings: CGRect(x: settingsX, y: by, width: bw, height: bh),
            .keys: CGRect(x: padSide, y: keysY, width: w - 2 * padSide, height: keysH),
            .trackpad: CGRect(x: padSide, y: padY, width: w - 2 * padSide, height: h - padBottom - padY)]
        if menus { targets[.menus] = CGRect(x: menusX, y: by, width: bw, height: bh) }
        return Screen(size: size, layout: P, stream: CGRect(x: 8, y: 8, width: w - 16, height: half - 16), targets: targets)
    }
    let compact = h < 560
    let (barH, pad, bw, bh): (CGFloat, CGFloat, CGFloat, CGFloat) = compact ? (78, 14, 64, 58) : (86, 22, 66, 66)
    let settingsX = w - pad - bw
    let desktopX = settingsX - (12 + bw)
    let keyboardX = settingsX - 2 * (12 + bw)
    let aaX = keyboardX - 12 - bw
    let menusX = aaX - 12 - bw
    let stripX = pad + bw + 12
    let by = (barH - bh) / 2
    let stream = CGRect(x: 8, y: barH + 8, width: w - 16, height: h - barH - 16)
    var targets: [TourTarget: CGRect] = [
        .stream: stream,
        .strip: CGRect(x: stripX, y: 5, width: (menus ? menusX : aaX) - 12 - stripX, height: barH - 9),
        .desktop: CGRect(x: desktopX, y: by, width: bw, height: bh),
        .settings: CGRect(x: settingsX, y: by, width: bw, height: bh)]
    if menus { targets[.menus] = CGRect(x: menusX, y: by, width: bw, height: bh) }
    return Screen(size: size, layout: L, stream: stream, targets: targets)
}
// The model against the plan's table (§6.3).
let duoInner = model(1000, 710), duoOuter = model(710, 500), duoUp = model(710, 1000), duoOuterUp = model(500, 710)
let seSide = model(667, 375), seUp = model(375, 667)
check(duoInner.layout == L && duoInner.stream == CGRect(x: 8, y: 94, width: 984, height: 608) && duoInner.targets[.strip]!.width == 566, "1000×710 as the table")
check(duoOuter.layout == L && duoOuter.stream == CGRect(x: 8, y: 86, width: 694, height: 406) && duoOuter.targets[.strip]!.width == 302, "710×500 as the table")
check(duoUp.layout == P && duoUp.stream == CGRect(x: 8, y: 8, width: 694, height: 484) && duoUp.targets[.strip]!.width == 378
      && duoUp.targets[.keys]! == CGRect(x: 14, y: 600, width: 682, height: 48) && duoUp.targets[.trackpad]! == CGRect(x: 14, y: 658, width: 682, height: 320), "710×1000 as the table")
check(duoOuterUp.layout == P && duoOuterUp.stream == CGRect(x: 8, y: 8, width: 484, height: 339) && duoOuterUp.targets[.strip]!.width == 200
      && duoOuterUp.targets[.keys]!.minY == 437 && duoOuterUp.targets[.keys]!.maxY == 533 && duoOuterUp.targets[.trackpad]!.maxY == 694, "500×710 as the table")
check(seSide.layout == L && seSide.stream == CGRect(x: 8, y: 86, width: 651, height: 281) && seSide.targets[.strip]!.width == 259, "667×375 as the table")
check(seUp.layout == P && seUp.stream == CGRect(x: 8, y: 8, width: 359, height: 318) && seUp.targets[.strip]!.width == 75
      && seUp.targets[.keys]!.minY == 416 && seUp.targets[.trackpad]! == CGRect(x: 14, y: 522, width: 347, height: 129), "375×667 as the table")

/// A phone held upright: PhonePortraitLayout's rects, where PortraitStreamScreen places its views and
/// so where they report themselves: the picture's pane, row 1's Desktop and Settings, the strip
/// as its thumbnails' band (the halo's 5 pt above, the badge's 6 below: WindowStrip.tourBand at the
/// strip's 6 pt pad), the six caps and the trackpad. `menus`: the Mac sent menus, and the Menus
/// button is at the end of row 2, under Settings (`l.menus`, placed there with an offset), the strip
/// ending a gap before it (`stripBesideMenus`).
func phoneModel(_ w: CGFloat, _ h: CGFloat, menus: Bool = false) -> Screen {
    let l = PhonePortraitLayout(size: CGSize(width: w, height: h))
    let pad = (PhonePortraitLayout.stripHeight - 50) / 2
    let strip = menus ? l.stripBesideMenus : l.strip
    let band = CGRect(x: strip.minX, y: strip.minY + max(0, pad - 5), width: strip.width,
                      height: strip.height - max(0, pad - 5) - max(0, pad - 6))
    var targets: [TourTarget: CGRect] = [
        .stream: l.picture, .strip: band,
        .desktop: l.buttons[PhonePortraitLayout.Button.desktop.rawValue],
        .settings: l.buttons[PhonePortraitLayout.Button.settings.rawValue],
        .keys: l.keys, .trackpad: l.trackpad]
    if menus { targets[.menus] = l.menus }
    return Screen(size: l.size, layout: F, stream: l.picture, targets: targets)
}
// The phones' stream screens upright (their screens less the top inset; the iPhone SE's status bar is
// 20 pt), and the Duo's outer display, which an iPhone Duo draws as a phone.
let proMax = phoneModel(440, 894), pro = phoneModel(402, 812), seTall = phoneModel(375, 647), duoPhone = phoneModel(500, 710)
check(proMax.stream == CGRect(x: 8, y: 8, width: 424, height: 265) && proMax.targets[.desktop]! == CGRect(x: 266, y: 297, width: 76, height: 50)
      && proMax.targets[.strip]! == CGRect(x: 6, y: 364, width: 428, height: 61) && proMax.targets[.keys]!.minY == 435
      && proMax.targets[.trackpad]! == CGRect(x: 14, y: 489, width: 412, height: 389), "the 18 Pro Max's rows: \(proMax.targets)")
check(seTall.stream.height == 224 && seTall.targets[.settings]!.minY == 256 && seTall.targets[.keys]!.minY == 394, "the SE's rows")

/// A phone held upright with Larger Picture: PhonePortraitLayout's rects above a keyboard this tall,
/// the picture's frame for a picture of `video`'s shape (PortraitStreamScreen places the pane there,
/// and it reports itself as the stream), the room it sits in, row 1's Apps and Desktop (beside the
/// Mac's Menus button, six to the row, the Menus button there too, or five), Settings, the caps and the
/// trackpad; no strip.
func largerModel(_ w: CGFloat, _ h: CGFloat, keyboard: CGFloat, video: CGSize = .zero, menus: Bool = true) -> Screen {
    let l = PhonePortraitLayout(size: CGSize(width: w, height: h), keyboard: keyboard)
    let row = menus ? l.buttonsBesideMenus : l.buttons
    let pane = l.pane(video: video)
    var targets: [TourTarget: CGRect] = [
        .stream: pane,
        .apps: row[PhonePortraitLayout.Button.apps.rawValue],
        .desktop: row[PhonePortraitLayout.Button.desktop.rawValue],
        .settings: row[PhonePortraitLayout.Button.settings.rawValue],
        .keys: l.keys, .trackpad: l.trackpad]
    if menus { targets[.menus] = l.menus }
    return Screen(size: l.size, layout: F, stream: pane, targets: targets, room: l.picture, thumbnails: false)
}
/// A picture of a 14-inch MacBook Pro's Desktop's shape (3024×1964, 1.54:1): with Larger Picture, a
/// window of that shape (the Desktop itself keeps the standard arrangement since 2026-10-15, below).
let macBook = CGSize(width: 3024, height: 1964)
let largerMacShape = largerModel(440, 894, keyboard: 320, video: macBook), largerFitted = largerModel(440, 894, keyboard: 320, video: CGSize(width: 848, height: 844))
let largerSE = largerModel(375, 647, keyboard: 233, video: macBook), largerFive = largerModel(440, 894, keyboard: 320, video: macBook, menus: false)
check(largerMacShape.stream == CGRect(x: 8, y: 8, width: 424, height: 275) && largerMacShape.room == CGRect(x: 8, y: 8, width: 424, height: 422)
      && largerMacShape.union(.bar)! == CGRect(x: 14, y: 454, width: 342, height: 50) && largerMacShape.targets[.keys]!.minY == 520
      && largerMacShape.targets[.trackpad]! == CGRect(x: 14, y: 574, width: 412, height: 304), "the 18 Pro Max with Larger Picture and a window of the Desktop's shape: \(largerMacShape.targets)")
check(largerFitted.stream == largerFitted.room!, "a window fitted to the room: the picture is the room")
check(largerFive.union(.bar)! == CGRect(x: 14, y: 454, width: 328, height: 50), "before the Mac's menus come: Apps to Desktop of five")
do {
    let menus = largerMacShape.targets[.menus]!, apps = largerMacShape.targets[.apps]!
    check(menus.size == apps.size && menus.minY == apps.minY && abs(menus.minX - (apps.maxX + PhonePortraitLayout.gap)) < 0.001,
          "Larger Picture's Menus button: row 1's second of six, a gap after Apps: \(menus)")
}
// The Menus button takes its room from the strip, so where it is drawn the bar card's lit span is the
// same sideways and in the halves; on a phone it ends under Settings, 8 pt short of where the strip's
// band ended (the strip's padding), and with Larger Picture it is between Apps and Aa. Desktop, the lit
// span's end, sits a button and a gap before Settings in every bar.
for (w, h) in [(1000, 710), (710, 500), (951, 669), (832, 440), (1376, 1032), (710, 1000), (500, 710), (669, 951), (1032, 1376)] as [(CGFloat, CGFloat)] {
    let plain = model(w, h), withMenus = model(w, h, menus: true)
    let desktop = plain.targets[.desktop]!, settings = plain.targets[.settings]!
    check(withMenus.union(.bar) == plain.union(.bar) && withMenus.targets[.menus]!.maxX < withMenus.targets[.desktop]!.minX
          && withMenus.targets[.strip]!.maxX + 12 == withMenus.targets[.menus]!.minX, "\(w)×\(h): the Menus button between the strip and Desktop, the lit span as before")
    check(desktop.maxX + 12 == settings.minX && plain.union(.bar)!.maxX == desktop.maxX && !plain.union(.bar)!.intersects(settings),
          "\(w)×\(h): the bar card's span ends at Desktop, Settings outside it")
}
let proMaxMenus = phoneModel(440, 894, menus: true)
check(proMaxMenus.targets[.menus]! == CGRect(x: 350, y: 369, width: 76, height: 50) && proMaxMenus.targets[.strip]! == CGRect(x: 6, y: 364, width: 336, height: 61)
      && proMaxMenus.union(.bar)! == CGRect(x: 6, y: 297, width: 420, height: 128), "the 18 Pro Max with menus: row 2's Menus under Settings: \(proMaxMenus.targets)")
do {
    var noMenus = largerMacShape.targets
    noMenus[.menus] = nil
    let without = Screen(size: largerMacShape.size, layout: F, stream: largerMacShape.stream, targets: noMenus, room: largerMacShape.room, thumbnails: false)
    check(without.union(.bar) == largerMacShape.union(.bar)
          && largerMacShape.targets[.menus]!.minX > largerMacShape.targets[.apps]!.maxX && largerMacShape.targets[.menus]!.maxX < largerMacShape.targets[.desktop]!.minX,
          "Larger Picture: the Menus button between Apps and Desktop, inside the lit span")
}

// MARK: - Where the card goes: an oracle from the plan's words

/// §6.3 in its own words, to hold `place` to them.
func oracle(_ s: Screen, _ topic: TourTopic, height h: CGFloat, width w: CGFloat, inset: CGFloat = 0) -> TourPlacement {
    let top: CGFloat = 16, bottom = s.size.height - 16 - inset
    let crease: CGFloat? = topHalf(s.size) ? (s.size.height / 2).rounded() : nil
    func centred(_ mid: CGFloat) -> CGFloat { max(16, min(mid - w / 2, s.size.width - 16 - w)) }
    let halfBottom = min((s.room ?? s.stream).maxY - 12, (crease ?? 10_000) - 16)
    if topic == .touch {
        let lowest = s.layout == L ? bottom : halfBottom
        if h <= lowest - top { return TourPlacement(card: CGRect(x: centred(s.stream.midX), y: max(top, min(s.stream.midY - h / 2, lowest - h)), width: w, height: h), tail: nil) }
        let reach = s.layout != L && crease == nil ? bottom : lowest
        return TourPlacement(card: CGRect(x: centred(s.stream.midX), y: top, width: w, height: min(h, reach - top)), tail: nil)
    }
    let t = s.union(topic)!
    let lit = t.insetBy(dx: -4, dy: -4)
    let x = centred(t.midX)
    let tip = max(x + 28, min(t.midX, x + w - 28))
    // Sideways: under its targets, as tall as its words or as the room to the bottom margin, where
    // its words scroll; over them (toward the top, no tail) only when that room is under 200 pt.
    if s.layout == L {
        let room = bottom - (t.maxY + 12)
        if h <= room || room >= 200 { return TourPlacement(card: CGRect(x: x, y: t.maxY + 12, width: w, height: min(h, room)), tail: TourTail(edge: .up, x: tip)) }
        let y = max(top, bottom - h)
        let card = CGRect(x: x, y: y, width: w, height: min(h, bottom - y))
        return TourPlacement(card: card, tail: nil, coversTargets: card.intersects(lit))
    }
    // Upright: a tail down only within 48 pt of its targets, and never across the crease.
    func down(_ card: CGRect) -> TourTail? {
        let near = t.minY - card.maxY <= 48 && t.minY >= card.maxY
        let across = crease.map { card.maxY <= $0 && $0 <= t.minY } ?? false
        return near && !across ? TourTail(edge: .down, x: tip) : nil
    }
    // In the picture's half; too tall for it, from the top margin down to 12 pt above its targets
    // (with a crease, the half); past that its words scroll. Over its targets, down to the bottom
    // margin, only when the room above them is under 200 pt and there is no crease.
    if halfBottom - h >= top { let card = CGRect(x: x, y: halfBottom - h, width: w, height: h); return TourPlacement(card: card, tail: down(card)) }
    let above = crease == nil ? min(bottom, max(top, t.minY - 12)) : halfBottom
    // A phone's controls sit mid-screen under a short picture: too tall above them, a card goes 12 pt
    // under them if it fits there, or if that room is the larger and holds a card, its tail up.
    if s.layout == F && h > above - top {
        let room = bottom - (t.maxY + 12)
        if h <= room || (room > above - top && room >= 200) {
            return TourPlacement(card: CGRect(x: x, y: t.maxY + 12, width: w, height: min(h, room)), tail: TourTail(edge: .up, x: tip))
        }
    }
    if crease != nil || h <= above - top || above - top >= 200 {
        // A phone's card stands 12 pt over its targets, growing toward the top; the halves' hangs
        // from the top margin.
        let card = CGRect(x: x, y: s.layout == F ? max(top, above - h) : top, width: w, height: min(h, above - top))
        return TourPlacement(card: card, tail: down(card))
    }
    let card = CGRect(x: x, y: top, width: w, height: min(h, bottom - top))
    return TourPlacement(card: card, tail: nil, coversTargets: card.intersects(lit))
}
func place(_ s: Screen, _ topic: TourTopic, height h: CGFloat, width w: CGFloat, inset: CGFloat = 0) -> TourPlacement {
    TourPolicy.place(card: CGSize(width: w, height: h), targets: s.union(topic), isStream: topic == .touch, screen: s.size,
                     layout: s.layout, stream: s.stream, room: s.room, bottomInset: inset)
}
func pinned(_ s: Screen, _ topic: TourTopic, _ h: CGFloat, _ expected: CGRect, tail: TourTail?, covers: Bool = false, line: Int = #line) {
    let w = TourPolicy.width(screen: s.size, layout: s.layout, accessibilityText: false)
    let p = place(s, topic, height: h, width: w)
    check(p == TourPlacement(card: expected, tail: tail, coversTargets: covers),
          "\(s.size) \(topic) h \(h): \(p.card) tail \(String(describing: p.tail)) covers \(p.coversTargets), expected \(expected) \(String(describing: tail)) covers \(covers)", line: line)
    check(p == oracle(s, topic, height: h, width: w), "\(s.size) \(topic) h \(h) against the oracle", line: line)
}
// 1000×710, the Duo flat: 360 pt; the bar's card 12 pt under the strip's band (82), tail up at the middle of
// the windows to Desktop (100 to 900).
pinned(duoInner, .touch, 262, CGRect(x: 320, y: 267, width: 360, height: 262), tail: nil)
pinned(duoInner, .bar, 230, CGRect(x: 320, y: 94, width: 360, height: 230), tail: TourTail(edge: .up, x: 500))
pinned(duoInner, .settings, 200, CGRect(x: 624, y: 88, width: 360, height: 200), tail: TourTail(edge: .up, x: 945))
pinned(duoInner, .bar, 640, CGRect(x: 320, y: 94, width: 360, height: 600), tail: TourTail(edge: .up, x: 500))   // under the bar still: its words scroll
pinned(duoInner, .whatsNew, 200, CGRect(x: 624, y: 88, width: 360, height: 200), tail: TourTail(edge: .up, x: 945))   // What's New: as Settings
pinned(duoInner, .touch, 900, CGRect(x: 320, y: 16, width: 360, height: 678), tail: nil)    // the screen less its margins: scrolls
// 710×500, the outer display on its side: 480 pt wide, below the compact bar (74).
pinned(duoOuter, .touch, 230, CGRect(x: 115, y: 174, width: 480, height: 230), tail: nil)
pinned(duoOuter, .bar, 230, CGRect(x: 115, y: 86, width: 480, height: 230), tail: TourTail(edge: .up, x: 355))
pinned(duoOuter, .settings, 230, CGRect(x: 214, y: 80, width: 480, height: 230), tail: TourTail(edge: .up, x: 664))
pinned(duoOuter, .settings, 420, CGRect(x: 214, y: 80, width: 480, height: 404), tail: TourTail(edge: .up, x: 664))   // scrolls, the button in view
pinned(duoOuter, .bar, 520, CGRect(x: 115, y: 86, width: 480, height: 398), tail: TourTail(edge: .up, x: 355))
// 710×1000, upright or half-folded: in the top half, its bottom at 480, no tail across the crease.
pinned(duoUp, .touch, 262, CGRect(x: 175, y: 119, width: 360, height: 262), tail: nil)
pinned(duoUp, .bar, 230, CGRect(x: 175, y: 250, width: 360, height: 230), tail: nil)
pinned(duoUp, .settings, 200, CGRect(x: 334, y: 280, width: 360, height: 200), tail: nil)
pinned(duoUp, .laptop, 330, CGRect(x: 175, y: 150, width: 360, height: 330), tail: nil)
pinned(duoUp, .laptop, 600, CGRect(x: 175, y: 16, width: 360, height: 464), tail: nil)     // never past the crease: scrolls
pinned(duoUp, .touch, 600, CGRect(x: 175, y: 16, width: 360, height: 464), tail: nil)
// 500×710, the outer display upright: the bar and settings cards point down at the window bar.
pinned(duoOuterUp, .touch, 262, CGRect(x: 70, y: 46.5, width: 360, height: 262), tail: nil)
pinned(duoOuterUp, .bar, 230, CGRect(x: 70, y: 105, width: 360, height: 230), tail: TourTail(edge: .down, x: 250))
pinned(duoOuterUp, .settings, 200, CGRect(x: 124, y: 135, width: 360, height: 200), tail: TourTail(edge: .down, x: 456))
pinned(duoOuterUp, .laptop, 300, CGRect(x: 70, y: 35, width: 360, height: 300), tail: nil)
pinned(duoOuterUp, .laptop, 330, CGRect(x: 70, y: 16, width: 360, height: 330), tail: nil)   // grows down over the window bar
pinned(duoOuterUp, .bar, 800, CGRect(x: 70, y: 16, width: 360, height: 338), tail: TourTail(edge: .down, x: 250))   // down to 12 pt above the bar
// 667×375, the iPhone SE sideways: 480 pt wide; the bar card fits under the bar at 230, and scrolls there when taller.
pinned(seSide, .touch, 200, CGRect(x: 93.5, y: 126.5, width: 480, height: 200), tail: nil)
pinned(seSide, .bar, 230, CGRect(x: 93.5, y: 86, width: 480, height: 230), tail: TourTail(edge: .up, x: 333.5))
pinned(seSide, .settings, 230, CGRect(x: 171, y: 80, width: 480, height: 230), tail: TourTail(edge: .up, x: 621))
pinned(seSide, .bar, 300, CGRect(x: 93.5, y: 86, width: 480, height: 273), tail: TourTail(edge: .up, x: 333.5))   // under the bar, scrolling
pinned(seSide, .settings, 500, CGRect(x: 171, y: 80, width: 480, height: 279), tail: TourTail(edge: .up, x: 621))
// 375×667, the iPhone SE upright: 343 pt, down to the window bar; laptop grows over it, never over the keys.
pinned(seUp, .touch, 262, CGRect(x: 16, y: 36, width: 343, height: 262), tail: nil)
pinned(seUp, .bar, 230, CGRect(x: 16, y: 84, width: 343, height: 230), tail: TourTail(edge: .down, x: 187.5))
pinned(seUp, .settings, 200, CGRect(x: 16, y: 114, width: 343, height: 200), tail: TourTail(edge: .down, x: 331))
pinned(seUp, .laptop, 330, CGRect(x: 16, y: 16, width: 343, height: 330), tail: nil)
pinned(seUp, .laptop, 700, CGRect(x: 16, y: 16, width: 343, height: 388), tail: TourTail(edge: .down, x: 187.5))   // never over the keys
// A phone held upright (the 18 Pro Max's stream screen, 440×894): a card that fits in the picture's
// short pane sits there with its tail down at row 1; the bar card, too tall for the room above the
// rows at the default size (273 pt against 269), goes 12 pt under the thumbnails with its tail up,
// and Settings too once it is taller than the room above it; the laptop card, too tall for the
// picture's pane, stands 12 pt over the keys, over rows 1 and 2 (not half of row 1).
pinned(proMax, .touch, 215, CGRect(x: 40, y: 33, width: 360, height: 215), tail: nil)
pinned(proMax, .bar, 230, CGRect(x: 40, y: 31, width: 360, height: 230), tail: TourTail(edge: .down, x: 220))
pinned(proMax, .bar, 273, CGRect(x: 40, y: 437, width: 360, height: 273), tail: TourTail(edge: .up, x: 220))
pinned(proMax, .bar, 600, CGRect(x: 40, y: 437, width: 360, height: 441), tail: TourTail(edge: .up, x: 220))
pinned(proMax, .settings, 160, CGRect(x: 64, y: 101, width: 360, height: 160), tail: TourTail(edge: .down, x: 388))
pinned(proMax, .settings, 400, CGRect(x: 64, y: 359, width: 360, height: 400), tail: TourTail(edge: .up, x: 388))
pinned(proMax, .laptop, 290, CGRect(x: 40, y: 133, width: 360, height: 290), tail: TourTail(edge: .down, x: 220))
pinned(proMax, .laptop, 500, CGRect(x: 40, y: 16, width: 360, height: 407), tail: TourTail(edge: .down, x: 220))
// The 18 Pro (402×812) and the iPhone SE (375×647): the bar card under the thumbnails, scrolling on
// the SE, where both rooms are short (228 above, 235 under); the laptop card stands over the keys.
pinned(pro, .bar, 273, CGRect(x: 21, y: 413, width: 360, height: 273), tail: TourTail(edge: .up, x: 201))
pinned(seTall, .bar, 230, CGRect(x: 16, y: 396, width: 343, height: 230), tail: TourTail(edge: .up, x: 187.5))
pinned(seTall, .bar, 320, CGRect(x: 16, y: 396, width: 343, height: 235), tail: TourTail(edge: .up, x: 187.5))
pinned(seTall, .settings, 230, CGRect(x: 16, y: 318, width: 343, height: 230), tail: TourTail(edge: .up, x: 329.5))
pinned(seTall, .laptop, 330, CGRect(x: 16, y: 52, width: 343, height: 330), tail: TourTail(edge: .down, x: 187.5))
// The Duo's outer display as a phone (500×710): a taller picture; a bar card too tall for the room
// above the rows (306) but taller still than the 220 under them stays above and scrolls.
// The halves never put a card under their bar, even where the room there is the larger (an
// upright window with its bar high up: only a phone does).
let highBar = TourPolicy.place(card: CGSize(width: 360, height: 300), targets: CGRect(x: 100, y: 150, width: 300, height: 50), isStream: false,
                               screen: CGSize(width: 500, height: 900), layout: P, stream: CGRect(x: 8, y: 8, width: 484, height: 100), bottomInset: 0)
check(highBar == TourPlacement(card: CGRect(x: 70, y: 16, width: 360, height: 300), tail: nil, coversTargets: true), "the halves: never under the bar: \(highBar)")
check(TourPolicy.place(card: CGSize(width: 360, height: 300), targets: CGRect(x: 100, y: 150, width: 300, height: 50), isStream: false,
                       screen: CGSize(width: 500, height: 900), layout: F, stream: CGRect(x: 8, y: 8, width: 484, height: 100), bottomInset: 0)
      == TourPlacement(card: CGRect(x: 70, y: 212, width: 360, height: 300), tail: TourTail(edge: .up, x: 250)), "a phone there: under its targets")
pinned(duoPhone, .bar, 273, CGRect(x: 70, y: 25, width: 360, height: 273), tail: TourTail(edge: .down, x: 250))
// Larger Picture on the 18 Pro Max (the room 424×422 from 8): the picture's card centred on the
// picture itself, a window of the Desktop's shape at 424×275, and free to grow into the room under it; every other card
// against the room, so the bar's and Settings' stand in the black under a short picture with their
// tails at row 1 (from 418, 36 pt over it); the laptop card too (its keys 102 pt under it: no tail).
pinned(largerMacShape, .touch, 230, CGRect(x: 40, y: 30.5, width: 360, height: 230), tail: nil)
pinned(largerMacShape, .touch, 380, CGRect(x: 40, y: 16, width: 360, height: 380), tail: nil)
pinned(largerMacShape, .bar, 230, CGRect(x: 16, y: 188, width: 360, height: 230), tail: TourTail(edge: .down, x: 185))
pinned(largerMacShape, .settings, 200, CGRect(x: 64, y: 218, width: 360, height: 200), tail: TourTail(edge: .down, x: 395))
pinned(largerMacShape, .laptop, 290, CGRect(x: 40, y: 128, width: 360, height: 290), tail: nil)
pinned(largerFitted, .bar, 230, CGRect(x: 16, y: 188, width: 360, height: 230), tail: TourTail(edge: .down, x: 185))
pinned(largerFitted, .touch, 230, CGRect(x: 40, y: 104, width: 360, height: 230), tail: nil)
// Without the room, the same cards stay in the short picture with no tail at row 1, 183 pt below.
check(TourPolicy.place(card: CGSize(width: 360, height: 230), targets: largerMacShape.union(.bar), isStream: false, screen: largerMacShape.size, layout: F,
                       stream: largerMacShape.stream, bottomInset: 0) == TourPlacement(card: CGRect(x: 16, y: 41, width: 360, height: 230), tail: nil),
      "without the room: in the short picture, no tail")
// The SE with Larger Picture (the room 359×262 above its 233 pt keyboard): the bar card in the room,
// its tail at row 1 (294).
pinned(largerSE, .bar, 230, CGRect(x: 16, y: 28, width: 343, height: 230), tail: TourTail(edge: .down, x: largerSE.union(.bar)!.midX))
check(abs(largerSE.union(.bar)!.midX - 1895.0 / 12) < 0.001, "the SE's bar targets: Apps to Desktop of six, centred at 157.9")
pinned(duoPhone, .bar, 320, CGRect(x: 70, y: 16, width: 360, height: 306), tail: TourTail(edge: .down, x: 250))
// A window too small for a card beside its targets (under 200 pt of room): only then over them, with
// no tail, and the dim then has no cutout or ring (coversTargets).
let tinySide = model(600, 290), tinyUp = model(330, 420)
pinned(tinySide, .settings, 190, CGRect(x: 104, y: 80, width: 480, height: 190), tail: TourTail(edge: .up, x: 554))   // fits: under it
pinned(tinySide, .settings, 250, CGRect(x: 104, y: 24, width: 480, height: 250), tail: nil, covers: true)             // 194 pt of room: over it
pinned(tinySide, .touch, 250, CGRect(x: 60, y: 24, width: 480, height: 250), tail: nil)                               // the picture's card: never "covers"
pinned(tinyUp, .bar, 180, CGRect(x: 16, y: 16, width: 298, height: 180), tail: TourTail(edge: .down, x: 165))       // grown, above the bar still
pinned(tinyUp, .bar, 250, CGRect(x: 16, y: 16, width: 298, height: 250), tail: nil, covers: true)                    // 193 pt above it: over it
// The home indicator's inset is the bottom margin's floor.
let phoneSide = model(832, 440)
let insetPlaced = place(phoneSide, .bar, height: 330, width: 480, inset: 20)
check(insetPlaced == TourPlacement(card: CGRect(x: 176, y: 86, width: 480, height: 318), tail: TourTail(edge: .up, x: 416)),
      "832×440 less 20: under the bar, down to the home indicator's margin, its words scrolling: \(insetPlaced)")
check(place(phoneSide, .bar, height: 300, width: 480, inset: 20) == TourPlacement(card: CGRect(x: 176, y: 86, width: 480, height: 300), tail: TourTail(edge: .up, x: 416)),
      "and one that fits is as tall as its words")
check(insetPlaced == oracle(phoneSide, .bar, height: 330, width: 480, inset: 20), "the inset, against the oracle")
// Targets not measured yet: centred in the picture.
check(TourPolicy.place(card: CGSize(width: 360, height: 200), targets: nil, isStream: false, screen: duoInner.size, layout: L,
                       stream: duoInner.stream, bottomInset: 0) == TourPlacement(card: CGRect(x: 320, y: 298, width: 360, height: 200), tail: nil),
      "no targets: centred in the picture")

// MARK: - Where the card goes: a grid of screens and card heights

var grid = 0
let widths: [CGFloat] = [320, 375, 414, 440, 500, 560, 600, 620, 667, 700, 710, 739, 744, 820, 834, 956, 1000, 1133, 1180, 1376]
let heights: [CGFloat] = [320, 375, 440, 500, 519, 520, 559, 560, 600, 667, 710, 744, 820, 894, 956, 999, 1000, 1100, 1133, 1376]
let cardHeights: [CGFloat] = [120, 230, 330, 450, 620, 900]
// Every screen of the grid, and at the sizes a phone has upright (under 600 pt wide, taller than
// wide) its own arrangement too.
var gridScreens: [Screen] = []
for w0 in widths {
    for h0 in heights {
        gridScreens.append(model(w0, h0))
        gridScreens.append(model(w0, h0, menus: true))
        if h0 > w0 && w0 < 600 {
            gridScreens.append(phoneModel(w0, h0))
            gridScreens.append(phoneModel(w0, h0, menus: true))
            // Larger Picture, where the room over the keyboard is 120 pt or more (on every phone it
            // applies to it is 262 or more, the SE's; Display Zoom at 320 pt wide does not take it),
            // above each keyboard measured.
            for keyboard: CGFloat in [233, 301, 310, 320] where h0 - keyboard - 152 >= 120 {
                let fitted = PhonePortraitLayout(size: CGSize(width: w0, height: h0), keyboard: keyboard).picture.size
                gridScreens.append(largerModel(w0, h0, keyboard: keyboard, video: macBook))
                gridScreens.append(largerModel(w0, h0, keyboard: keyboard, video: CGSize(width: fitted.width * 2, height: fitted.height * 2), menus: false))
            }
        }
    }
}
for s in gridScreens {
    for ax in [false, true] {
        let w = TourPolicy.width(screen: s.size, layout: s.layout, accessibilityText: ax)
        for topic in TourPolicy.steps(s.layout, voiceOver: false) + [.whatsNew] {
            for h in cardHeights {
                for inset: CGFloat in [0, 21] {
                    grid += 1
                    let p = place(s, topic, height: h, width: w, inset: inset)
                    let o = oracle(s, topic, height: h, width: w, inset: inset)
                    let label = "\(s.size) \(topic) ax \(ax) h \(h) inset \(inset)"
                    guard p == o else { check(false, "\(label): \(p) against the oracle's \(o)"); continue }
                    let c = p.card
                    let bottom = s.size.height - 16 - inset
                    let crease = TourPolicy.crease(s.size)
                    let t = topic == .touch ? s.stream : s.union(topic)!
                    let lit = t.insetBy(dx: -4, dy: -4)
                    // Inside the margins, as tall as it wants or as the room allows.
                    if !(c.minX >= 16 - 0.001 && c.maxX <= s.size.width - 16 + 0.001 && c.minY >= 16 && c.maxY <= bottom + 0.001 && c.height <= h) {
                        check(false, "\(label): \(c) outside the margins"); continue
                    }
                    if let crease, c.maxY > crease || (p.tail?.edge == .down && c.maxY + 7 > crease) {
                        check(false, "\(label): \(c) crosses the crease"); continue
                    }
                    if let tail = p.tail {
                        if c.intersects(lit) { check(false, "\(label): a tail on a card over its targets"); continue }
                        if topic == .touch { check(false, "\(label): a tail on the picture's card"); continue }
                        if tail.x < c.minX + 28 - 0.001 || tail.x > c.maxX - 28 + 0.001 { check(false, "\(label): the tip off the straight edge"); continue }
                        if s.layout == L && (tail.edge != .up || c.minY != t.maxY + 12) { check(false, "\(label): a landscape tail not up from its place"); continue }
                        if s.layout != L && tail.edge == .down && (t.minY - c.maxY > 48 || t.minY < c.maxY) { check(false, "\(label): a portrait tail too far"); continue }
                        // Up, upright, only from a phone's card 12 pt under its targets.
                        if s.layout != L && tail.edge == .up && (s.layout != F || c.minY != t.maxY + 12) { check(false, "\(label): an upright tail up away from its place"); continue }
                    }
                    if topic != .touch {
                        // Never over its own targets while the room beside them holds the card,
                        // or any card (200 pt): the lit control stays in view at every text size.
                        let roomAbove: CGFloat = crease != nil ? .infinity : min(bottom, t.minY - 12) - 16
                        let roomBelow = bottom - (t.maxY + 12)
                        let room = s.layout == L ? roomBelow : s.layout == F ? max(roomAbove, roomBelow) : roomAbove
                        if c.intersects(lit) && (room >= 200 || h <= room) { check(false, "\(label): over its targets with \(room) pt beside them"); continue }
                        if p.coversTargets != c.intersects(lit) { check(false, "\(label): coversTargets \(p.coversTargets) for \(c)"); continue }
                    } else if p.coversTargets {
                        check(false, "\(label): the picture's card hides its ring"); continue
                    }
                    if topic != .touch && s.layout == L {
                        let room = bottom - (t.maxY + 12)
                        let holds = h <= room || room >= 200
                        // Under its targets with a tail up, as tall as its words or as the room.
                        if holds && (c.minY != t.maxY + 12 || c.height != min(h, room) || p.tail?.edge != .up) { check(false, "\(label): not under its targets: \(c)"); continue }
                        // Only a room too small for a card makes it grow toward the top, tail-less.
                        if !holds && (c.maxY != bottom || p.tail != nil) { check(false, "\(label): grew wrongly to \(c)"); continue }
                    }
                    if topic != .touch && s.layout != L {
                        let halfBottom = min((s.room ?? s.stream).maxY - 12, (crease ?? 10_000) - 16)
                        let roomAbove = min(bottom, max(16, t.minY - 12)) - 16
                        // A phone's card 12 pt under its targets, its tail up: only when it did not
                        // fit above them, and it fits under them or has the larger room there.
                        let under = s.layout == F && c.minY == t.maxY + 12
                        if under && (h <= roomAbove || p.tail?.edge != .up) { check(false, "\(label): under its targets while it fits above: \(c)"); continue }
                        // In the picture's half while it fits; past it only down to its targets' top,
                        // and without a crease.
                        if h <= halfBottom - 16 && c.maxY != halfBottom { check(false, "\(label): not at the picture's bottom"); continue }
                        if c.maxY > halfBottom + 0.001 && crease != nil { check(false, "\(label): past the picture's half with a crease"); continue }
                        // Grown: the halves' from the top margin, a phone's standing 12 pt over its targets.
                        let stands = s.layout == F && c.maxY == min(bottom, max(16, t.minY - 12))
                        if h > halfBottom - 16 && c.minY != 16 && !under && !stands { check(false, "\(label): grew, but not from the top"); continue }
                        if !p.coversTargets && !under && c.maxY > t.minY - 12 + 0.001 { check(false, "\(label): closer than 12 pt to its targets: \(c)"); continue }
                        // Only a phone goes under; the halves keep their cards above.
                        if s.layout == P && c.minY > t.minY { check(false, "\(label): the halves' card under its targets"); continue }
                    }
                    if abs(c.width - w) > 0.001 { check(false, "\(label): width \(c.width) not \(w)"); continue }
                    // The card draws its tail from the height it was laid out at: placed again at
                    // that height, it must land where it is, tail and all.
                    let again = place(s, topic, height: c.height, width: w, inset: inset)
                    if again != p { check(false, "\(label): placed again at \(c.height) it moves to \(again)"); continue }
                    check(true, "")
                }
            }
        }
    }
}
check(grid >= 400, "the grid covers \(grid) placements")

// MARK: - The iPhone Duo's real sizes, with its fold (iOS 27.1; docs/iphone-duo-plan.md)

// The stream screen's sizes on the iOS 27.1 simulator (the status bar hidden on the inner display held
// upright, shown sideways: 867 pt, its strip at the side; 951 if it were hidden there too; the cover
// less its camera's strip), and the fold as the device reports it there.
let bookSize = CGSize(width: 951, height: 669), uprightSize = CGSize(width: 669, height: 951)
let bookBand = CGRect(x: 455.5, y: 0, width: 40, height: 669), laptopBand = CGRect(x: 0, y: 455.5, width: 669, height: 40)
let bookInfo = FoldInfo.known(bookBand), laptopInfo = FoldInfo.known(laptopBand), flatInfo = FoldInfo.known(nil)
/// The halves split at `picture` and `controls` (DuoPosture.portraitSplit), the inner display's metrics.
func halvesModel(_ w: CGFloat, _ h: CGFloat, picture: CGFloat, controls: CGFloat) -> Screen {
    let (padTop, padSide, padBottom, gap, barH, bw, bh, thumbPad, capH): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) =
        (12, 14, 22, 10, 78, 64, 58, 10, 48)
    let barY = controls + padTop
    let settingsX = w - padSide - bw
    let desktopX = settingsX - (12 + bw)
    let aaX = settingsX - 2 * (12 + bw)
    let stripX = padSide + bw + 12
    let by = barY + (barH - bh) / 2
    let keysY = barY + barH + gap
    let padY = keysY + capH + gap
    let stream = CGRect(x: 8, y: 8, width: w - 16, height: picture - 16)
    return Screen(size: CGSize(width: w, height: h), layout: P, stream: stream, targets: [
        .stream: stream,
        .strip: CGRect(x: stripX, y: barY + thumbPad - 5, width: aaX - 12 - stripX, height: barH - (thumbPad - 5) - (thumbPad - 6)),
        .desktop: CGRect(x: desktopX, y: by, width: bw, height: bh),
        .settings: CGRect(x: settingsX, y: by, width: bw, height: bh),
        .keys: CGRect(x: padSide, y: keysY, width: w - 2 * padSide, height: capH),
        .trackpad: CGRect(x: padSide, y: padY, width: w - 2 * padSide, height: h - padBottom - padY)])
}
/// The landscape bar at 951 pt, and in the book pose its strip ending 12 pt short of the fold
/// (DuoPosture.bookBar: 343.5 pt; the right group keeps its size, 55.5 pt past the fold).
let flatLandscape = model(951, 669)
let bookScreen: Screen = {
    var targets = flatLandscape.targets
    targets[.strip] = CGRect(x: 100, y: 5, width: 343.5, height: 77)
    return Screen(size: bookSize, layout: L, stream: flatLandscape.stream, targets: targets)
}()
/// The book pose as this build draws it, the status bar's strip shown at the side (867 pt): the bar
/// at DuoPosture.bookBar's compact width and 7 pt gaps (Menus at 497, Aa 568, Keyboard 639, Desktop 710,
/// Settings 781), the strip ending 7 pt short of the fold (93 to 448.5); open flat sideways the bar as before.
let book867Size = CGSize(width: 867, height: 669)
let flatLandscape867 = model(867, 669)
let book867: Screen = {
    var targets = flatLandscape867.targets
    targets[.strip] = CGRect(x: 93, y: 5, width: 355.5, height: 77)
    targets[.desktop] = CGRect(x: 710, y: 10, width: 64, height: 66)
    targets[.settings] = CGRect(x: 781, y: 10, width: 64, height: 66)
    return Screen(size: book867Size, layout: L, stream: flatLandscape867.stream, targets: targets)
}()
let laptop = halvesModel(669, 951, picture: 455, controls: 496), flatUpright = halvesModel(669, 951, picture: 424, controls: 424)
let duoCover = phoneModel(382, 678), duoCoverSide = model(594, 466)
check(flatLandscape.stream == CGRect(x: 8, y: 94, width: 935, height: 567) && flatLandscape.targets[.desktop]!.minX == 785
      && flatLandscape.targets[.settings]!.minX == 863, "951×669 as the stream screen lays it out")
check(laptop.stream == CGRect(x: 8, y: 8, width: 653, height: 439) && laptop.targets[.keys]!.minY == 596 && laptop.targets[.trackpad]!.maxY == 929,
      "669×951 half-folded: the picture above the fold, the controls from 496")
func placeDuo(_ s: Screen, _ topic: TourTopic, height h: CGFloat, fold: FoldInfo, ax: Bool = false, inset: CGFloat = 0) -> TourPlacement {
    let w = TourPolicy.width(screen: s.size, layout: s.layout, accessibilityText: ax, fold: fold, targets: s.union(topic))
    return TourPolicy.place(card: CGSize(width: w, height: h), targets: s.union(topic), isStream: topic == .touch, screen: s.size,
                            layout: s.layout, stream: s.stream, bottomInset: inset, fold: fold)
}
func duoPinned(_ s: Screen, _ topic: TourTopic, _ h: CGFloat, _ fold: FoldInfo, _ expected: CGRect, tail: TourTail?, line: Int = #line) {
    let p = placeDuo(s, topic, height: h, fold: fold)
    check(p == TourPlacement(card: expected, tail: tail), "\(s.size) \(topic) h \(h): \(p.card) tail \(String(describing: p.tail)), expected \(expected) \(String(describing: tail))", line: line)
}
// The crease: the fold's real top upright, half-folded; none open flat; as before when unknown.
check(TourPolicy.crease(uprightSize) == 476, "669×951 inferred, as before: the middle, rounded")
check(TourPolicy.crease(uprightSize, laptopInfo) == 455.5, "the laptop pose: the fold's top")
check(TourPolicy.crease(uprightSize, flatInfo) == nil && TourPolicy.crease(bookSize, bookInfo) == nil && TourPolicy.crease(bookSize, flatInfo) == nil,
      "open flat, and the book pose: no crease across")
check(TourPolicy.crease(CGSize(width: 669, height: 869), .known(CGRect(x: 0, y: 373.5, width: 669, height: 40))) == 373.5, "the status bar shown")
// The width: a page holds it in the book pose.
check(TourPolicy.width(screen: bookSize, layout: L, accessibilityText: false, fold: bookInfo) == 360, "the book pose: 360")
check(TourPolicy.width(screen: bookSize, layout: L, accessibilityText: true, fold: bookInfo) == 439.5, "the book pose at accessibility sizes: a page's 439.5")
check(TourPolicy.width(screen: bookSize, layout: L, accessibilityText: true, fold: flatInfo) == 560
      && TourPolicy.width(screen: uprightSize, layout: P, accessibilityText: true, fold: laptopInfo) == 560, "open flat and upright: 560")
check(TourPolicy.width(screen: CGSize(width: 594, height: 466), layout: L, accessibilityText: false, fold: flatInfo) == 480, "the cover on its side: 480")
// With the status bar's strip (867 pt) the trailing page is 355.5: a card about Settings is that wide,
// beside it; one about the strip or the picture keeps the leading page's 360 (439.5 at accessibility
// sizes).
check(TourPolicy.width(screen: book867Size, layout: L, accessibilityText: false, fold: bookInfo, targets: book867.union(.settings)) == 355.5,
      "867, Settings: the trailing page's 355.5")
check(TourPolicy.width(screen: book867Size, layout: L, accessibilityText: true, fold: bookInfo, targets: book867.union(.settings)) == 355.5,
      "867, Settings, accessibility sizes: 355.5")
check(TourPolicy.width(screen: book867Size, layout: L, accessibilityText: false, fold: bookInfo, targets: book867.union(.bar)) == 360
      && TourPolicy.width(screen: book867Size, layout: L, accessibilityText: true, fold: bookInfo, targets: book867.union(.touch)) == 439.5,
      "867, the bar and the picture: the leading page")
check(TourPolicy.width(screen: book867Size, layout: L, accessibilityText: false, fold: bookInfo) == 360, "867, no targets yet: the wider page")
// The book pose: the picture's card on the leading page, against the fold; a bar card that would
// cross it goes onto the page its middle is on (the windows to Desktop: 100 to 851, the middle 475.5 on the
// fold's own middle, the leading page); one clear of it stays centred on its targets.
duoPinned(bookScreen, .touch, 262, bookInfo, CGRect(x: 95.5, y: 246.5, width: 360, height: 262), tail: nil)
duoPinned(bookScreen, .bar, 230, bookInfo, CGRect(x: 95.5, y: 94, width: 360, height: 230), tail: TourTail(edge: .up, x: 427.5))
duoPinned(bookScreen, .settings, 200, bookInfo, CGRect(x: 575, y: 88, width: 360, height: 200), tail: TourTail(edge: .up, x: 896))
// The book pose as drawn, 867 pt: the picture's card and the bar's on the leading page against the
// fold; Settings' on the trailing page, beside the button, with its tail at it (the review: at 360 pt
// it went to the far page, its tail clamped at the card's edge).
check(book867.targets[.strip]!.maxX == 448.5 && book867.targets[.settings]!.maxX == 845 && book867.stream == CGRect(x: 8, y: 94, width: 851, height: 567),
      "867×669 as the stream screen lays it out")
duoPinned(book867, .touch, 262, bookInfo, CGRect(x: 95.5, y: 246.5, width: 360, height: 262), tail: nil)
duoPinned(book867, .bar, 230, bookInfo, CGRect(x: 95.5, y: 94, width: 360, height: 230), tail: TourTail(edge: .up, x: 427.5))   // the windows to Desktop: the leading page
duoPinned(book867, .whatsNew, 200, bookInfo, CGRect(x: 495.5, y: 88, width: 355.5, height: 200), tail: TourTail(edge: .up, x: 813))   // What's New: as Settings
duoPinned(book867, .settings, 200, bookInfo, CGRect(x: 495.5, y: 88, width: 355.5, height: 200), tail: TourTail(edge: .up, x: 813))
duoPinned(flatLandscape867, .settings, 200, flatInfo, CGRect(x: 491, y: 88, width: 360, height: 200), tail: TourTail(edge: .up, x: 812))
// Open flat sideways: as before, across the middle.
duoPinned(flatLandscape, .touch, 262, flatInfo, CGRect(x: 295.5, y: 246.5, width: 360, height: 262), tail: nil)
check(placeDuo(flatLandscape, .bar, height: 230, fold: flatInfo) == placeDuo(flatLandscape, .bar, height: 230, fold: .inferred), "open flat: the fold changes nothing")
// The laptop pose: in the picture above the fold, never across it, no tail across it.
duoPinned(laptop, .touch, 262, laptopInfo, CGRect(x: 154.5, y: 96.5, width: 360, height: 262), tail: nil)
duoPinned(laptop, .laptop, 330, laptopInfo, CGRect(x: 154.5, y: 105, width: 360, height: 330), tail: nil)
duoPinned(laptop, .settings, 200, laptopInfo, CGRect(x: 293, y: 235, width: 360, height: 200), tail: nil)
duoPinned(laptop, .whatsNew, 330, laptopInfo, CGRect(x: 293, y: 105, width: 360, height: 330), tail: nil)   // What's New above the fold
duoPinned(laptop, .laptop, 600, laptopInfo, CGRect(x: 154.5, y: 16, width: 360, height: 419), tail: nil)   // never past the fold: scrolls
// Open flat upright: no crease, the pane at the picture's shape (16:10 here, 424 pt).
duoPinned(flatUpright, .laptop, 330, flatInfo, CGRect(x: 154.5, y: 74, width: 360, height: 330), tail: nil)
duoPinned(flatUpright, .touch, 600, flatInfo, CGRect(x: 154.5, y: 16, width: 360, height: 600), tail: nil)   // grows past the picture: no fold
duoPinned(flatUpright, .settings, 200, flatInfo, CGRect(x: 293, y: 204, width: 360, height: 200), tail: TourTail(edge: .down, x: 623))
// The cover: no fold; the phone's and the compact sideways placements, as before.
for topic in TourPolicy.steps(F, voiceOver: false) {
    check(placeDuo(duoCover, topic, height: 230, fold: flatInfo) == placeDuo(duoCover, topic, height: 230, fold: .inferred), "the cover upright, \(topic)")
}
for topic in TourPolicy.steps(L, voiceOver: false) {
    check(placeDuo(duoCoverSide, topic, height: 230, fold: flatInfo) == placeDuo(duoCoverSide, topic, height: 230, fold: .inferred), "the cover on its side, \(topic)")
}
// Every card at every height and text size: the book pose's on one page, the laptop pose's above
// the fold; within the margins; a tail only on the card's straight edge.
var duoGrid = 0
for (s, fold) in [(bookScreen, bookInfo), (book867, bookInfo), (laptop, laptopInfo), (flatLandscape, flatInfo), (flatLandscape867, flatInfo),
                  (flatUpright, flatInfo), (duoCover, flatInfo), (duoCoverSide, flatInfo)] {
    for ax in [false, true] {
        for topic in TourPolicy.steps(s.layout, voiceOver: false) + [.whatsNew] {
            for h in stride(from: CGFloat(80), through: 1000, by: 40) {
                for inset: CGFloat in [0, 34] {
                    duoGrid += 1
                    let p = placeDuo(s, topic, height: h, fold: fold, ax: ax, inset: inset)
                    let c = p.card
                    let label = "\(s.size) \(fold) \(topic) ax \(ax) h \(h) inset \(inset)"
                    check(c.minX >= 16 - 0.001 && c.maxX <= s.size.width - 16 + 0.001 && c.minY >= 16 - 0.001
                          && c.maxY <= s.size.height - 16 - inset + 0.001, "\(label): within the margins, \(c)")
                    if let band = fold.verticalBand {
                        check(c.maxX <= band.minX + 0.001 || c.minX >= band.maxX - 0.001, "\(label): on one page, \(c)")
                        // On the page its targets are on (the picture's: the leading one).
                        if let t = s.union(topic), topic != .touch {
                            check(t.midX <= band.midX ? c.maxX <= band.minX + 0.001 : c.minX >= band.maxX - 0.001, "\(label): beside its targets, \(c)")
                        }
                    }
                    if let band = fold.horizontalBand, !p.coversTargets {
                        check(c.maxY <= band.minY - 16 + 0.001, "\(label): above the fold, \(c)")
                        if let tail = p.tail { check(tail.edge != .down || c.maxY + 7 <= band.minY, "\(label): a tail across the fold") }
                    }
                    if let tail = p.tail { check(tail.x >= c.minX + 28 - 0.001 && tail.x <= c.maxX - 28 + 0.001, "\(label): the tip on the straight edge") }
                    check(placeDuo(s, topic, height: c.height, fold: fold, ax: ax, inset: inset) == p, "\(label): placed again where it is")
                }
            }
        }
    }
}
check(duoGrid == 3360, "the Duo's grid: \(duoGrid) placements (five screens of three steps and What's New sideways, three of four and What's New upright)")

// MARK: - The words

// Every combination of the copy inputs that AppShare exposes.
let allOn = TourFeatures(menus: true, holdThenDrag: true, desktopStops: 3, fullScreen: true,
                         arrowKeys: false, hideThumbnails: false)
let everyFeatures: [TourFeatures] = {
    var out: [TourFeatures] = []
    for menus in [false, true] { for hold in [false, true] { for stops in [1, 2, 3] {
        for full in [false, true] { for arrows in [nil, false, true] as [Bool?] {
            for tuck in [nil, false, true] as [Bool?] {
                out.append(TourFeatures(menus: menus, holdThenDrag: hold, desktopStops: stops,
                                        fullScreen: full, arrowKeys: arrows, hideThumbnails: tuck))
            }
        } } } } }
    return out
}()
check(Set(everyFeatures.map { "\($0)" }).count == 216, "the 216 combinations differ")
let iPhoneOn = allOn
let iPadOn: TourFeatures = { var f = allOn; f.arrowKeys = nil; f.hideThumbnails = nil; return f }()
let defaults = TourFeatures(menus: true)
check(defaults.holdThenDrag && defaults.desktopStops == 1 && defaults.fullScreen
      && defaults.arrowKeys == nil && defaults.hideThumbnails == nil, "the defaults for an iPad and one display")
func with(_ base: TourFeatures = allOn, _ change: (inout TourFeatures) -> Void) -> TourFeatures {
    var f = base
    change(&f)
    return f
}
func words(_ t: TourTopic, _ layout: TourLayout, mac: String = "Mac mini", device: String = "iPad", voiceOver: Bool = false,
           first: Bool = false, onItsSide: Bool = false, thumbnails: Bool = true, features: TourFeatures = allOn) -> TourCopy {
    TourPolicy.copy(t, layout, mac: mac, device: device, voiceOver: voiceOver, firstOfRun: first, keysOnItsSide: onItsSide,
                    thumbnails: thumbnails, features: features)
}
func texts(_ c: TourCopy) -> [String] { c.rows.map(\.text) }
func count(_ s: String) -> Int { s.split(whereSeparator: { $0 == " " || $0 == "\u{00A0}" }).count }   // a no-break space parts words too: four arrows are four

// Expected AppShare copy with Mac mini and an iPad unless specified.
let T1 = "Tap to click. Touch and hold to right-click."
let T2drag = "Drag to scroll. Hold, then drag to move windows or select text.", T2 = "Drag to scroll."
let T3 = "Pinch to magnify the stream up to 5×.", T4 = "Apple Pencil can point and click."
let B1 = "Window thumbnails switch windows. Touch and hold a thumbnail for its window controls."
let B1VO = "Window thumbnails offer Close window, Minimize window, Full screen, Move left and Move right. Swipe up or down."
let B1Apps = "Apps lists apps on Mac mini. Tap the active app again to cycle its windows."
let B1AppsVO = "Apps lists apps on Mac mini. Select the active app again to cycle its windows."
let B2 = "Menus shows commands for the current Mac app."
let B3one = "Desktop switches to the full display on Mac mini."
let B3steps = "Desktop switches to the full display. Tap it again to cycle through Mac mini’s displays."
let B3stepsVO = "Desktop switches to the full display. Select it again to cycle through Mac mini’s displays."
let G1 = "Full Screen hides AppShare’s controls. Swipe in from the left edge to bring them back."
let G1VO = "Full Screen hides AppShare’s controls. The Show Controls action, or the escape gesture, brings them back."
let G2 = "Disconnect is pinned at the bottom.", G3 = "Take the Tour and What’s New are under About."
let G4 = "Hold your iPad upright for a trackpad and keys."
let K1 = "cmd, opt, ctrl and shift stay on for the next key or click: tap cmd, then C, to copy."
let K1VO = "cmd, opt, ctrl and shift stay on for the next key: cmd, then C, copies."
let K2 = "Tap with two fingers on the trackpad to right-click.", K3 = "Touch and hold the trackpad, then drag, to move a window or select text."
let ARROWS = "←\u{00A0}↓\u{00A0}↑\u{00A0}→"
let K4off = "Arrow Keys adds \(ARROWS) to this row when enabled in Settings.", K4on = "Arrow Keys is on. Swipe this row to reach \(ARROWS)."
let W2on = "Hold, Then Drag is on. Pause with a finger down before dragging a window or selecting text."
let W2off = "Hold, Then Drag is off. Turn it on under Input for touch dragging and text selection."
let W3off = "Arrow Keys adds \(ARROWS) to the key row when enabled in Settings.", W3on = "Arrow Keys is on. Swipe the key row to reach \(ARROWS)."
let W3onVO = "Arrow Keys is on. Use the Show the arrow keys action in the key row."
let W4off = "Hide Thumbnails While Typing frees up space for the keyboard. Turn it on under Display."
let W4on = "Hide Thumbnails While Typing is on. With the phone upright, opening the keyboard hides the thumbnails."
let W5 = "Lock this Mac when the last device leaves is optional in AppShare Settings › Devices on the Mac."

check(TouchHold.title == "Hold, Then Drag" && PhoneKeyRow.Copy.title == "Arrow Keys" && PhoneKeyboardLift.Copy.title == "Hide Thumbnails While Typing"
      && FullScreenPolicy.Copy.rowTitle == "Full Screen", "the switches' titles as Settings writes them")
check(FullScreenPolicy.Copy.hintLine == "Swipe in from the left edge to bring them back." && FullScreenPolicy.Copy.action == "Show Controls",
      "Full Screen's way back, as its hint and its VoiceOver action say it")

// The picture's card: the gestures, the hold's drag after the scroll while Hold, Then Drag is on, the pinch, and the
// Pencil on an iPad.
let touchPad = words(.touch, L, first: true)
check(touchPad.title == "Control Your Mac" && touchPad.subtitle == "Control Mac mini with touch.", "touch: title and subtitle")
check(texts(touchPad) == [T1, T2drag, T3, T4], "touch on iPad: \(texts(touchPad))")
check(touchPad.rows.map(\.symbol) == ["hand.tap", "hand.draw", "plus.magnifyingglass", "applepencil"], "touch's symbols")
check(touchPad.rows[0].spans == [TourSpan(text: "Tap", strong: true), TourSpan(text: " to click. ", strong: false),
                                 TourSpan(text: "Touch and hold", strong: true), TourSpan(text: " to right-click.", strong: false)], "the gestures' names semibold")
check(touchPad.rows[1].spans.filter(\.strong).map(\.text) == ["Drag", "Hold, then drag"], "the drag's two names")
check(touchPad.hint == "The picture of Mac mini fills the screen below the bar.", "touch's hint sideways")
check(words(.touch, P).hint == "The picture of Mac mini fills the top half of the screen." && words(.touch, F).hint == "The picture of Mac mini is at the top of the screen.",
      "touch's hint upright and on a phone")
check(texts(words(.touch, L, device: "iPhone")) == [T1, T2drag, T3], "no Pencil row on iPhone")
check(texts(words(.touch, L, features: with { $0.holdThenDrag = false })) == [T1, T2, T3, T4], "Hold, Then Drag off: the scroll alone")
check(words(.touch, L, mac: "").subtitle == "Control your Mac with touch." && words(.touch, P, mac: "").hint == "The picture of your Mac fills the top half of the screen.",
      "the “your Mac” fallback")
for f in everyFeatures {
    for layout in [L, P, F] {
        for device in ["iPad", "iPhone"] {
            let label = "\(layout) \(device) \(f)"
            let c = words(.touch, layout, device: device, first: true, features: f)
            check(texts(c) == [T1, f.holdThenDrag ? T2drag : T2, T3] + (device == "iPad" ? [T4] : []), "the picture's card follows Hold, Then Drag and the device alone: \(label)")
            // Nothing else on any card changes with Hold, Then Drag, but What's New's row of it.
            let off = with(f) { $0.holdThenDrag = !f.holdThenDrag }
            for voiceOver in [false, true] {
                for step in TourPolicy.steps(layout, voiceOver: voiceOver) where step != .touch {
                    check(words(step, layout, device: device, voiceOver: voiceOver, first: true, features: f)
                          == words(step, layout, device: device, voiceOver: voiceOver, first: true, features: off),
                          "no other basic changes with Hold, Then Drag: \(step) vo \(voiceOver) \(label)")
                }
            }
        }
    }
}

// The bar's card: the windows (Apps with Larger Picture's), Menus while it shows, Desktop by the Mac's stops.
let barL = words(.bar, L)
check(barL.title == "Windows and Desktop" && barL.subtitle == nil, "bar: title, no subtitle")
check(texts(barL) == [B1, B2, B3steps], "bar sideways: \(texts(barL))")
check(barL.rows.map(\.symbol) == ["hand.point.up.left", "filemenu.and.selection", "desktopcomputer"], "bar's symbols")
check(texts(words(.bar, L, features: with { $0.desktopStops = 1 })) == [B1, B2, B3one], "one display has no second stop")
check(texts(words(.bar, L, features: with { $0.menus = false })) == [B1, B3steps], "no Menus button on screen: no Menus row")
check(texts(words(.bar, P)) == [B1, B2, B3steps] && texts(words(.bar, F, device: "iPhone")) == [B1, B2, B3steps], "the same in the halves and on a phone")
check(barL.hint == "In the bar at the top, from the windows to Desktop." && words(.bar, P).hint == "In the bar below the picture, from the windows to Desktop.", "bar's hints")
check(words(.bar, F).hint == "Under the picture: Desktop in the first row, the windows and Menus in the second."
      && words(.bar, F, features: with { $0.menus = false }).hint == "Under the picture: Desktop in the first row, the windows in the second.", "a phone's bar hints")
let barLarger = words(.bar, F, device: "iPhone", thumbnails: false)
check(texts(barLarger) == [B1Apps, B2, B3steps] && barLarger.rows[0].symbol == "magnifyingglass"
      && barLarger.rows[0].spans.first == TourSpan(text: "Apps", strong: true), "Larger Picture's bar card: Apps for the windows")
check(barLarger.hint == "Under the picture, in the row of buttons: Apps, Menus and Desktop."
      && words(.bar, F, thumbnails: false, features: with { $0.menus = false }).hint == "Under the picture, in the row of buttons: Apps and Desktop.",
      "Larger Picture's bar hints")
check(texts(words(.bar, F, device: "iPhone", voiceOver: true, thumbnails: false)) == [B1AppsVO, B2, B3stepsVO], "Larger Picture's bar card under VoiceOver")
check(texts(words(.bar, L, voiceOver: true)) == [B1VO, B2, B3stepsVO], "bar under VoiceOver")
check(texts(words(.bar, L, mac: "Studio", features: with { $0.desktopStops = 1 })).last == "Desktop switches to the full display on Studio.", "the Mac's name in Desktop's row")
check([L, P].allSatisfy { layout in TourTopic.allCases.allSatisfy { words($0, layout, thumbnails: false) == words($0, layout) } },
      "no thumbnails changes no words sideways or in the halves")
for f in everyFeatures {
    let bar = words(.bar, L, features: f)
    let desktop = f.desktopStops < 2 ? B3one : B3steps
    check(texts(bar) == [B1] + (f.menus ? [B2] : []) + [desktop] && bar.title == "Windows and Desktop", "the bar card follows the Menus button and the stops: \(f)")
    check(texts(words(.bar, F, device: "iPhone", features: f)) == texts(bar) && texts(words(.bar, P, features: f)) == texts(bar), "…in every layout: \(f)")
}

// Settings: Full Screen while it can hide the controls here, Disconnect, the tour's two rows; sideways, the upright row.
let settingsL = words(.settings, L)
check(settingsL.title == "Session Settings" && settingsL.subtitle == "Mac mini’s settings above this iPad’s." && settingsL.hint == "The last button in the bar.",
      "settings: title, subtitle (the pane's two parts), hint")
check(texts(settingsL) == [G1, G2, G3, G4], "settings sideways on iPad: \(texts(settingsL))")
check(settingsL.rows.map(\.symbol) == ["arrow.up.left.and.arrow.down.right", "xmark.circle", "questionmark.circle", "ipad"], "settings' symbols on iPad")
check(settingsL.rows[2].spans.filter(\.strong).map(\.text) == [TourPolicy.takeTourTitle, TourPolicy.whatsNewTitle], "the tour's rows by their names")
check(texts(words(.settings, P)) == [G1, G2, G3] && texts(words(.settings, F, device: "iPhone")) == [G1, G2, G3], "no upright row when upright")
check(texts(words(.settings, L, features: with { $0.fullScreen = false })) == [G2, G3, G4], "Split View, Slide Over: no Full Screen row")
check(texts(words(.settings, L, voiceOver: true)) == [G1VO, G2, G3, G4], "under VoiceOver: VoiceOver's way back")
check(texts(words(.settings, L, device: "iPhone")).last == "Hold your iPhone upright for a trackpad and keys."
      && words(.settings, L, device: "iPhone").rows.last?.symbol == "iphone", "the upright row on iPhone")
check(words(.settings, F, device: "iPhone").hint == "The last button in the row under the picture." && words(.settings, F, device: "iPhone").subtitle == "Mac mini’s settings above this iPhone’s.",
      "a phone's settings card")
for f in everyFeatures {
    check(texts(words(.settings, L, features: f)) == (f.fullScreen ? [G1] : []) + [G2, G3, G4], "the Settings card follows Full Screen alone: \(f)")
}

// The laptop half's card.
let laptopFirst = words(.laptop, P, first: true)
check(laptopFirst.title == "Keys and Trackpad" && laptopFirst.subtitle == "This upright layout includes keys and a trackpad.", "laptop as a run's first card")
check(words(.laptop, P, first: false).subtitle == nil, "laptop's subtitle only as a run's first")
check(texts(laptopFirst) == [K1, K2, K3], "laptop: \(texts(laptopFirst))")
check(laptopFirst.rows[0].spoken == "Command, Option, Control and Shift stay on for the next key or click: tap Command, then C, to copy.", "the caps spoken by name")
check(laptopFirst.rows[2].spans.filter(\.strong).map(\.text) == ["Touch and hold", "then drag"], "two names in the drag row")
check(laptopFirst.rows.map(\.symbol) == ["command", "cursorarrow.click.2", "hand.draw"], "laptop's symbols")
check(laptopFirst.hint == "Below the bar: the row of keys, then the trackpad.", "laptop's hint")
let laptopPhone = words(.laptop, F, device: "iPhone", first: true)
check(texts(laptopPhone) == [K1, K2, K3, K4off] && laptopPhone.rows.last?.symbol == "arrowkeys", "a phone's laptop card: Arrow Keys last: \(texts(laptopPhone))")
check(laptopPhone.rows.last?.spoken == "Arrow Keys adds arrow keys to this row when enabled in Settings.", "the arrows read as words")
check(texts(words(.laptop, F, device: "iPhone", features: with { $0.arrowKeys = true })).last == K4on
      && words(.laptop, F, device: "iPhone", features: with { $0.arrowKeys = true }).rows.last?.spoken == "Arrow Keys is on. Swipe this row to reach the arrow keys.",
      "Arrow Keys on: where they are")
check(laptopPhone.hint == "Under the windows: the row of keys, then the trackpad." && words(.laptop, F, first: true, thumbnails: false).hint == "Under the buttons: the row of keys, then the trackpad.",
      "a phone's laptop hints")
check(words(.laptop, F, device: "iPhone", voiceOver: true, first: true).rows.map(\.spoken)
      == ["Command, Option, Control and Shift stay on for the next key: Command, then C, copies.", "Arrow Keys adds arrow keys to this row when enabled in Settings."],
      "a phone's laptop card under VoiceOver")
check(words(.laptop, F, device: "iPhone", voiceOver: true, features: with { $0.arrowKeys = true }).rows.last?.spoken == "Arrow Keys is on. Use the Show the arrow keys action in this row.",
      "Arrow Keys on, under VoiceOver: no swipe")
check(texts(words(.laptop, P, voiceOver: true, first: true)) == [K1VO], "the halves under VoiceOver: the caps alone")
for f in everyFeatures {
    check(texts(words(.laptop, F, device: "iPhone", first: true, features: f)) == [K1, K2, K3] + (f.arrowKeys.map { [$0 ? K4on : K4off] } ?? []),
          "Arrow Keys' row where it is offered: \(f)")
    check(texts(words(.laptop, P, first: true, features: f)) == [K1, K2, K3], "never in the halves: \(f)")
}
// The iPhone Duo open: its keys and trackpad come with the device on its side (the laptop pose, open
// flat upright), so the words say so where an iPhone's and the Duo's cover's say upright.
let duoSettings = words(.settings, L, device: "iPhone", onItsSide: true)
check(texts(duoSettings).last == "Turn your iPhone on its side for a trackpad and keys." && duoSettings.rows.last?.symbol == "iphone"
      && duoSettings.rows.last?.spans.first == TourSpan(text: "Turn your iPhone on its side", strong: true), "the Duo's inner display sideways")
check(texts(duoSettings).dropLast() == texts(words(.settings, L, device: "iPhone")).dropLast(), "the Duo: the other rows as before")
check(words(.laptop, P, device: "iPhone", first: true, onItsSide: true).subtitle == "This sideways layout includes keys and a trackpad.", "the Duo's laptop card")
check(words(.laptop, P, device: "iPhone", first: false, onItsSide: true).subtitle == nil, "…only as a run's first")
for t in [TourTopic.touch, .bar, .whatsNew] {
    for layout in [L, P] { check(words(t, layout, onItsSide: true) == words(t, layout), "\(t) \(layout): the same words on the Duo") }
}

// What's New uses only the offered device controls and the existing opt-in Mac lock setting.
let newPad = words(.whatsNew, L, features: iPadOn)
check(newPad.title == "What’s New in AppShare" && newPad.subtitle == nil && newPad.hint == "The last button in the bar.",
      "What's New: title, no subtitle, the Settings button's hint")
check(texts(newPad) == [W2on, W5] && newPad.rows.map(\.symbol) == ["hand.draw", "lock"], "What's New on an iPad")
let newPhone = words(.whatsNew, F, device: "iPhone")
check(texts(newPhone) == [W2on, W3off, W4off, W5], "What's New on an iPhone: \(texts(newPhone))")
check(newPhone.rows.map(\.symbol) == ["hand.draw", "arrowkeys", "rectangle.compress.vertical", "lock"], "the iPhone card's symbols")
check(newPhone.hint == "The last button in the row under the picture.", "the Settings button's place on a phone")
check(texts(words(.whatsNew, L, features: with(iPadOn) { $0.holdThenDrag = false })) == [W2off, W5], "Hold, Then Drag turned off")
check(texts(words(.whatsNew, F, device: "iPhone", features: with { $0.arrowKeys = true; $0.hideThumbnails = true })) == [W2on, W3on, W4on, W5],
      "an iPhone's two switches turned on")
check(texts(words(.whatsNew, L, voiceOver: true, features: iPadOn)) == [W5], "under VoiceOver: no Hold, Then Drag gesture")
check(words(.whatsNew, F, device: "iPhone", voiceOver: true).rows.map(\.spoken)
      == ["Arrow Keys adds arrow keys to the key row when enabled in Settings.", W4off, W5], "the iPhone card under VoiceOver")
check(words(.whatsNew, F, device: "iPhone", voiceOver: true, features: with { $0.arrowKeys = true }).rows.first?.spoken == W3onVO,
      "Arrow Keys on, under VoiceOver")
check(newPad.rows.map { $0.spans.filter(\.strong).map(\.text) } == [["Hold, Then Drag"], ["Lock this Mac when the last device leaves"]],
      "What's New names each feature as Settings does")
for f in everyFeatures {
    for voiceOver in [false, true] {
        for device in ["iPad", "iPhone"] {
            let c = words(.whatsNew, F, device: device, voiceOver: voiceOver, features: f)
            let label = "\(device) vo \(voiceOver) \(f)"
            let hold = voiceOver ? [] : [f.holdThenDrag ? W2on : W2off]
            let arrows = f.arrowKeys.map { [$0 ? (voiceOver ? W3onVO : W3on) : W3off] } ?? []
            let tuck = f.hideThumbnails.map { [$0 ? W4on : W4off] } ?? []
            check(texts(c) == hold + arrows + tuck + [W5], "What's New follows offered controls: \(label)")
            check(c.title == "What’s New in AppShare" && c.rows.count <= 4, "What's New's title and row budget: \(label)")
            check([L, P].allSatisfy { words(.whatsNew, $0, device: device, voiceOver: voiceOver, features: f).rows == c.rows }, "What's New's rows in every layout: \(label)")
        }
    }
}

// The budget: one idea a card, at most four rows per card, no row over 20 words, and these
// totals for a run (title, subtitle and rows) with everything there; What's New alone is an upgrader's whole tour.
func basicsRun(_ layout: TourLayout, device: String, voiceOver: Bool = false, features: TourFeatures = allOn, onItsSide: Bool = false) -> [TourCopy] {
    TourPolicy.steps(layout, voiceOver: voiceOver).enumerated().map { i, t in
        words(t, layout, device: device, voiceOver: voiceOver, first: i == 0, onItsSide: onItsSide, features: features)
    }
}
func wordCount(_ cards: [TourCopy]) -> Int {
    cards.reduce(0) { $0 + count($1.title) + ($1.subtitle.map(count) ?? 0) + $1.rows.reduce(0) { $0 + count($1.text) } }
}
check(basicsRun(L, device: "iPad", features: iPadOn).map(\.rows.count) == [4, 3, 4] && basicsRun(P, device: "iPad", features: iPadOn).map(\.rows.count) == [4, 3, 3, 3]
      && basicsRun(F, device: "iPhone", features: iPhoneOn).map(\.rows.count) == [3, 3, 3, 4] && basicsRun(L, device: "iPhone", features: iPhoneOn).map(\.rows.count) == [3, 3, 4],
      "rows a card: an iPad 4, 3, 4 on its side and 4, 3, 3, 3 upright; an iPhone 3, 3, 3, 4 upright and 3, 3, 4 on its side")
check(wordCount(basicsRun(L, device: "iPad", features: iPadOn)) <= 134 && wordCount(basicsRun(P, device: "iPad", features: iPadOn)) <= 170
      && wordCount(basicsRun(F, device: "iPhone", features: iPhoneOn)) <= 176 && wordCount(basicsRun(L, device: "iPhone", features: iPhoneOn)) <= 128,
      "the basics' words: \(wordCount(basicsRun(L, device: "iPad", features: iPadOn))) on an iPad on its side, \(wordCount(basicsRun(P, device: "iPad", features: iPadOn))) upright, \(wordCount(basicsRun(F, device: "iPhone", features: iPhoneOn))) on an iPhone upright, \(wordCount(basicsRun(L, device: "iPhone", features: iPhoneOn))) on its side")
check(wordCount([words(.whatsNew, L, features: iPadOn)]) == 39 && wordCount([words(.whatsNew, F, device: "iPhone", features: iPhoneOn)]) == 69,
      "What's New's words: \(wordCount([words(.whatsNew, L, features: iPadOn)])) on an iPad, \(wordCount([words(.whatsNew, F, device: "iPhone", features: iPhoneOn)])) on an iPhone")
var mostRows = 0, mostNew = 0, mostWords = 0
// The screens a device has: an iPad on its side and upright (the halves); an iPhone on its side and upright (with
// Larger Picture too); the Duo's inner display on its side and in the laptop pose (its keys "on its side").
let screens: [(layout: TourLayout, device: String, onItsSide: Bool, thumbnails: Bool)] = [
    (L, "iPad", false, true), (P, "iPad", false, true), (L, "iPhone", false, true), (F, "iPhone", false, true), (F, "iPhone", false, false),
    (L, "iPhone", true, true), (P, "iPhone", true, true)]
for screen in screens {
    for voiceOver in [false, true] {
        for f in everyFeatures {
            for step in TourPolicy.steps(screen.layout, voiceOver: voiceOver) + [.whatsNew] {
                let c = words(step, screen.layout, device: screen.device, voiceOver: voiceOver, first: true, onItsSide: screen.onItsSide,
                              thumbnails: screen.thumbnails, features: f)
                if step == .whatsNew { mostNew = max(mostNew, c.rows.count) } else { mostRows = max(mostRows, c.rows.count) }
                for row in c.rows {
                    mostWords = max(mostWords, count(row.text))
                    let label = "\(step) \(screen) vo \(voiceOver): \(row.text)"
                    // A control's name first, semibold, and a sentence's end.
                    check(row.spans.first?.strong == true && row.text.hasSuffix("."), "a row starts with the name of what it is about and ends a sentence: \(label)")
                    // Gone with tour version 2: "New:" marks, the passwords row, Aa and the Keyboard button.
                    check(!row.text.contains("New:") && !row.text.lowercased().contains("password") && !row.text.contains("Aa")
                          && !row.spans.contains(TourSpan(text: "Keyboard", strong: true)), "nothing of tour version 2's: \(label)")
                    // Read whole: its words, but the caps by name and the arrows as words.
                    check(!row.spoken.isEmpty && row.spoken.hasSuffix(".") && !row.spoken.contains(row.symbol) && !row.spoken.contains("←")
                          && (row.spoken == row.text || row.symbol == "command" || row.symbol == "arrowkeys"), "read whole: \(label)")
                    if voiceOver {
                        let spoken = row.spoken.lowercased()
                        check(!spoken.contains("tap") && !spoken.contains("touch and hold") && !spoken.contains("slide") && !spoken.contains("drag")
                              && !spoken.contains("pinch") && (!spoken.contains("swipe") || spoken.contains("swipe up or down")),
                              "a gesture in a VoiceOver row: \(label)")
                    }
                }
            }
        }
    }
}
check(mostRows == 4 && mostNew == 4 && mostWords <= 20, "at most four rows a basic (\(mostRows)), four on What's New (\(mostNew)), \(mostWords) words a row at most")

// MARK: - Larger Picture only while a window streams (Noah, 2026-10-15)
//
// "When in Desktop mode, there is negative space on the bottom": the Desktop, which Aa never resizes,
// and nothing streaming keep the standard arrangement with the switch on. The tour sees what
// StreamScreen hands it: Larger Picture's rule (PhonePortraitLayout.largerPicture(switchOn:streaming:))
// placed by keyboard(for:largerPicture:foldable:), the targets, the room and the thumbnails from that.
// With the switch on, the Desktop's and nothing's tour is the switch off's (the strip lit, its words,
// every card where it was); a window's is Larger Picture's (Apps lit, the room).
func streamScreen(_ w: CGFloat, _ h: CGFloat, switchOn: Bool, streaming: PhonePortraitLayout.Streaming, video: CGSize = macBook,
                  hinge: Bool = false) -> Screen {
    let size = CGSize(width: w, height: h)
    let keyboard = PhonePortraitLayout.keyboard(for: size, largerPicture: PhonePortraitLayout.largerPicture(switchOn: switchOn, streaming: streaming),
                                                foldable: hinge)
    return keyboard.map { largerModel(w, h, keyboard: $0, video: video) } ?? phoneModel(w, h)
}
func same(_ a: Screen, _ b: Screen) -> Bool {
    a.size == b.size && a.layout == b.layout && a.stream == b.stream && a.targets == b.targets && a.room == b.room && a.thumbnails == b.thumbnails
}
/// Every card of the layout, by its words and its place at a few heights, as the tour shows them on `s`.
func tourOf(_ s: Screen, voiceOver: Bool = false) -> [String] {
    let w = TourPolicy.width(screen: s.size, layout: s.layout, accessibilityText: false)
    return TourPolicy.steps(s.layout, voiceOver: voiceOver).flatMap { topic -> [String] in
        let copy = words(topic, s.layout, device: "iPhone", voiceOver: voiceOver, first: true, thumbnails: s.thumbnails)
        let lit = TourPolicy.targets(topic, s.layout, thumbnails: s.thumbnails).compactMap { s.targets[$0] }.map { "\($0)" }
        let places = [CGFloat(120), 230, 380].map { "\(place(s, topic, height: $0, width: w))" }
        return ["\(topic)", copy.title, copy.hint, copy.subtitle ?? ""] + texts(copy) + lit + places
    }
}
let uprightPhones: [(String, CGFloat, CGFloat)] = [("18 Pro Max", 440, 894), ("15 Pro", 393, 793), ("18 Pro", 402, 812),
                                                   ("17e", 390, 797), ("13 mini", 375, 762), ("SE", 375, 647)]
for (name, w, h) in uprightPhones {
    let off = phoneModel(w, h)
    for streaming in [PhonePortraitLayout.Streaming.desktop, .nothing] {
        let what = streaming == .desktop ? "the Desktop" : "nothing"
        for video in [macBook, CGSize.zero, CGSize(width: 1512, height: 949)] {
            let on = streamScreen(w, h, switchOn: true, streaming: streaming, video: video)
            check(same(on, off) && on.thumbnails && on.room == nil && on.stream == off.stream,
                  "\(name) (\(Int(w))×\(Int(h))), the switch on while \(what) streams (a \(Int(video.width))×\(Int(video.height)) picture): the switch off's screen, the strip and no room")
            check(tourOf(on) == tourOf(off) && tourOf(on, voiceOver: true) == tourOf(off, voiceOver: true),
                  "\(name), the switch on while \(what) streams: the tour is the switch off's, every card's words, lights and places (under VoiceOver too)")
        }
        check(TourPolicy.targets(.bar, F, thumbnails: streamScreen(w, h, switchOn: true, streaming: streaming).thumbnails) == [.strip, .menus, .desktop],
              "\(name), the switch on while \(what) streams: the bar card lights the thumbnails, Menus and Desktop")
    }
    let keyboard = PhonePortraitLayout.keyboardHeight(for: CGSize(width: w, height: h))
    for video in [macBook, CGSize(width: 848, height: 844)] {
        let window = streamScreen(w, h, switchOn: true, streaming: .window, video: video)
        let larger = largerModel(w, h, keyboard: keyboard, video: video)
        check(same(window, larger) && !window.thumbnails && window.room != nil && tourOf(window) == tourOf(larger),
              "\(name), the switch on while a window streams: Larger Picture's tour as before (Apps lit, the cards against the room)")
    }
    check(TourPolicy.targets(.bar, F, thumbnails: streamScreen(w, h, switchOn: true, streaming: .window).thumbnails) == [.apps, .menus, .desktop]
            && tourOf(streamScreen(w, h, switchOn: true, streaming: .window)) != tourOf(off),
          "\(name), a window: the bar card lights Apps, Menus and Desktop, so the tour differs from the Desktop's")
    check(tourOf(off).contains("Windows and Desktop") && !tourOf(off).contains("whatsNew"), "\(name): the bar's card; What's New no basic")
    check(PhonePortraitLayout.Streaming.allCases.allSatisfy { same(streamScreen(w, h, switchOn: false, streaming: $0), off) },
          "\(name), the switch off: the standard tour whatever streams")
}
check(PhonePortraitLayout.Streaming.allCases.allSatisfy { same(streamScreen(382, 678, switchOn: true, streaming: $0, hinge: true), phoneModel(382, 678)) },
      "the iPhone Duo's cover (a hinge): the standard tour whatever streams, the switch on or off")
// Noah's 15 Pro with the Desktop: the branch's bar card stood in the black under the Desktop's
// 377×244 with its tail at row 1; now it is the standard arrangement's, its tail on the thumbnails.
do {
    let branch = largerModel(393, 793, keyboard: 301, video: macBook), now = streamScreen(393, 793, switchOn: true, streaming: .desktop)
    let w = TourPolicy.width(screen: now.size, layout: F, accessibilityText: false)
    check(branch.stream.size == CGSize(width: 377, height: 244) && branch.room!.size == CGSize(width: 377, height: 340)
            && now.stream.size == CGSize(width: 377, height: 235) && now.room == nil
            && place(now, .bar, height: 230, width: w) == place(phoneModel(393, 793), .bar, height: 230, width: w)
            && place(now, .bar, height: 230, width: w) != place(branch, .bar, height: 230, width: w),
          "the 15 Pro with the Desktop: the 16:10 pane (377×235), the bar card the switch off's, not in the black under a 377×244 Desktop")
}

check(TourPolicy.spokenTitle(barL, index: 1, count: 3) == "Windows and Desktop, step 2 of 3", "VoiceOver hears the count")
check(TourPolicy.spokenTitle(newPad, index: 4, count: 5) == "What’s New in AppShare, step 5 of 5", "…on What's New after the basics")
check(TourPolicy.spokenTitle(newPad, index: 0, count: 1) == "What’s New in AppShare" && TourPolicy.spokenTitle(laptopFirst, index: 0, count: 1) == "Keys and Trackpad",
      "a one-card run has no count")
check(TourPolicy.skipTitle == "Skip" && TourPolicy.nextTitle == "Next" && TourPolicy.doneTitle == "Done", "the buttons")
check(TourPolicy.skipHint == "Closes the tour. You can open it again from Settings.", "Skip's hint")
check(TourPolicy.openSettingsTitle == "Open Settings" && TourPolicy.openSettingsHint == "Finishes What’s New and returns to the session settings.", "What's New's Open Settings")
check(TourPolicy.takeTourTitle == "Take the Tour" && TourPolicy.whatsNewTitle == "What’s New", "the Settings rows")
check(TourPolicy.takeTourFootnote(device: "iPad") == "Review the controls on this iPad or see what’s new in AppShare.", "their footnote")
check(TourPolicy.takeTourHint(device: "iPhone") == "Walks through the Mac controls on this iPhone." && TourPolicy.whatsNewHint == "Shows recent AppShare controls and settings.", "their hints")

enum FVal: Equatable {
    case missing
    case flag(Bool)
    case token(String)
}

enum FTok: Equatable {
    case id(String), op(String), not, lparen, rparen, eof
}

struct FParser {
    var toks: [FTok]
    var i = 0
    func peek() -> FTok { i < toks.count ? toks[i] : .eof }
    mutating func pop() -> FTok {
        let t = peek()
        if i < toks.count { i += 1 }
        return t
    }
}

enum FocusKnown { case permission, hint }

indirect enum FExpr {
    case id(String)
    case known(FocusKnown)
    case not(FExpr)
    case binary(String, FExpr, FExpr)
}

struct FocusScene {
    var settingsOpen = false
    var tourOnScreen = false
    var fileClaim = false
    var hintShown = true
    var sceneActive = true
    var pictureReady = true
    var focusReady = true
    var export = false
    var overlayShown = false
    var drawerOpen = false
    var menusOpen = false
    var windowPickerPresented = false
    var confirmDisconnect = false
    var composer = false
    var macTerminal = false
    var tourHandoff = false
    var allowed = false
}

func fTokenize(_ text: String) -> [FTok] {
    let chars = Array(text)
    var i = 0
    var out: [FTok] = []
    func ident(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }
    while i < chars.count {
        let c = chars[i]
        if c.isWhitespace { i += 1; continue }
        if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
            while i < chars.count && chars[i] != "\n" { i += 1 }
            continue
        }
        if i + 1 < chars.count {
            let two = String(chars[i...i + 1])
            if two == "==" || two == "!=" || two == "&&" || two == "||" {
                out.append(.op(two)); i += 2; continue
            }
        }
        if c == "!" { out.append(.not); i += 1; continue }
        if c == "(" { out.append(.lparen); i += 1; continue }
        if c == ")" { out.append(.rparen); i += 1; continue }
        if c == "{" || c == "}" { return [] }
        if c == "." || ident(c) {
            let start = i
            if c == "." { i += 1 }
            while i < chars.count && ident(chars[i]) { i += 1 }
            while i < chars.count && chars[i] == "." && i + 1 < chars.count && ident(chars[i + 1]) {
                i += 1
                while i < chars.count && ident(chars[i]) { i += 1 }
            }
            out.append(.id(String(chars[start..<i])))
            continue
        }
        i += 1
    }
    return out
}

func fParse(_ text: String) -> FExpr? {
    var p = FParser(toks: fTokenize(text))
    guard !p.toks.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
    if p.toks.isEmpty { return nil }
    guard let expr = fOr(&p), case .eof = p.peek() else { return nil }
    return expr
}

func fOr(_ p: inout FParser) -> FExpr? {
    guard var left = fAnd(&p) else { return nil }
    while case .op("||") = p.peek() {
        _ = p.pop()
        guard let right = fAnd(&p) else { return nil }
        left = .binary("||", left, right)
    }
    return left
}

func fAnd(_ p: inout FParser) -> FExpr? {
    guard var left = fUnary(&p) else { return nil }
    while case .op("&&") = p.peek() {
        _ = p.pop()
        guard let right = fUnary(&p) else { return nil }
        left = .binary("&&", left, right)
    }
    return left
}

func fUnary(_ p: inout FParser) -> FExpr? {
    if case .not = p.peek() {
        _ = p.pop()
        guard let inner = fUnary(&p) else { return nil }
        return .not(inner)
    }
    return fPrimary(&p)
}

func fPrimary(_ p: inout FParser) -> FExpr? {
    if case .lparen = p.peek() {
        _ = p.pop()
        guard let inner = fOr(&p), case .rparen = p.pop() else { return nil }
        return inner
    }
    if case .op(let op) = p.peek(), op == "==" || op == "!=" {
        return nil
    }
    // comparison is unary-level right? No, I folded comparison into unary incorrectly.
    guard case .id(let name) = p.pop() else { return nil }
    if case .op(let op) = p.peek(), op == "==" || op == "!=" {
        _ = p.pop()
        guard let right = fUnary(&p) else { return nil }
        return .binary(op, .id(name), right)
    }
    return .id(name)
}

func fResolve(_ name: String, _ scene: FocusScene) -> FVal? {
    switch name {
    case "nil": return .missing
    case "true": return .flag(true)
    case "false": return .flag(false)
    case "settingsOpen": return .flag(scene.settingsOpen)
    case "overlayShown": return .flag(scene.overlayShown)
    case "drawerOpen": return .flag(scene.drawerOpen)
    case "menusOpen": return .flag(scene.menusOpen)
    case "windowPickerPresented": return .flag(scene.windowPickerPresented)
    case "confirmDisconnect": return .flag(scene.confirmDisconnect)
    case "pictureReady": return .flag(scene.pictureReady)
    case "client.scopedFieldFocusReady": return .flag(scene.focusReady)
    case "tour": return scene.tourOnScreen ? .token("tour") : .missing
    case "tourHandoff": return scene.tourHandoff ? .token("handoff") : .missing
    case "tourFileClaim": return scene.fileClaim ? .token("claim") : .missing
    case "fileReceiver.export": return scene.export ? .token("export") : .missing
    case "composerTarget": return scene.composer ? .token("composer") : .missing
    case "client.macTerminal": return scene.macTerminal ? .token("terminal") : .missing
    case "scenePhase": return .token(scene.sceneActive ? "active" : "inactive")
    case ".active": return .token("active")
    default: return nil
    }
}

func fSame(_ a: FVal, _ b: FVal) -> Bool {
    switch (a, b) {
    case (.missing, .missing): return true
    case (.flag(let x), .flag(let y)): return x == y
    case (.token(let x), .token(let y)): return x == y
    default: return false
    }
}

func fEval(_ expr: FExpr, _ scene: FocusScene) -> FVal? {
    switch expr {
    case .known(.permission): return .flag(scene.allowed)
    case .known(.hint): return .flag(scene.hintShown)
    case .id(let name): return fResolve(name, scene)
    case .not(let inner):
        guard case .flag(let value)? = fEval(inner, scene) else { return nil }
        return .flag(!value)
    case .binary(let op, let left, let right):
        guard let lv = fEval(left, scene), let rv = fEval(right, scene) else { return nil }
        switch op {
        case "&&":
            guard case .flag(let a) = lv, case .flag(let b) = rv else { return nil }
            return .flag(a && b)
        case "||":
            guard case .flag(let a) = lv, case .flag(let b) = rv else { return nil }
            return .flag(a || b)
        case "==": return .flag(fSame(lv, rv))
        case "!=": return .flag(!fSame(lv, rv))
        default: return nil
        }
    }
}

func fEvalBool(_ text: String, _ scene: FocusScene) -> Bool? {
    guard let expr = fParse(text), case .flag(let value)? = fEval(expr, scene) else { return nil }
    return value
}

func replaceIdent(_ text: String, _ name: String, with replacement: String) -> String {
    let chars = Array(text)
    let want = Array(name)
    var out = ""
    var i = 0
    func ident(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
    while i < chars.count {
        if chars[i] == want[0] {
            var j = 0
            while j < want.count && i + j < chars.count && chars[i + j] == want[j] { j += 1 }
            let before = i == 0 || !ident(chars[i - 1])
            let after = i + j >= chars.count || !ident(chars[i + j])
            if j == want.count && before && after {
                out += replacement
                i += j
                continue
            }
        }
        out.append(chars[i])
        i += 1
    }
    return out
}

// The view `body`, from its opening brace through the hint handler, is compared token by
// token with the shipped view. Comments are dropped, so a commented-out copy is never the
// handler that is read. A `#if` / `#else` / `#endif` that encloses `body`, or sits inside it,
// is rejected: the shipped view has none. The only holes are the expressions assigned to
// scopedFieldKeyboard in the two focus handlers. A hole accepts the shipped expression, or
// names the evaluator models. `allowed` counts only in the handler whose closure binds it.
// A declaration of a modeled name that the shipped file does not have is rejected. Every
// reference to the keyboard, `canFocusScopedField`, and `scopedFieldFocus` must be the shipped
// reference, in the same function and order. The hole is still evaluated, so a modeled
// expression that asks for the keyboard during handoff fails that check.
var focusFlowError = ""
var focusFlowReported = ""

let focusPredicateAnchor = [".", "onChange", "(", "of", ":", "canFocusScopedField"]
let focusHintAnchor = [".", "onChange", "(", "of", ":", "client", ".", "scopedFieldFocus", ")", "{", "_", ",", "hint", "in"]
let focusMapFocus = ["client", ".", "scopedFieldFocus", ".", "map", "{", "$0", ".", "state", "!=", ".", "none", "}", "==", "true"]
let focusMapHint = ["hint", ".", "map", "{", "$0", ".", "state", "!=", ".", "none", "}", "==", "true"]
let focusHintMark = "\u{0}"
let focusHoleNames: Set<String> = [
    "nil", "true", "false", "settingsOpen", "overlayShown", "drawerOpen", "menusOpen",
    "windowPickerPresented", "confirmDisconnect", "pictureReady", "client.scopedFieldFocusReady",
    "tour", "tourHandoff", "tourFileClaim", "fileReceiver.export", "composerTarget",
    "client.macTerminal", "scenePhase", ".active",
]
let expectedFocusRegistrations = [
    "body of : canFocusScopedField , initial : true ) { _ , allowed in",
    "body of : client . scopedFieldFocus ) { _ , hint in",
    "scopedPictureContent of : client . scopedFieldFocus ) { _ , _ in",
]
let expectedFocusWrites = [
    "- = false",
    "body = false }",
    "body hole",
    "body hole",
    "toggleStreamKeyboard toggle",
    "toggleStreamKeyboard toggle",
    "startTour = false",
    "replayTour = false",
    "prepareMacTerminalInput = false",
    "scopedLaptopControls = false }",
]
let focusWatchedNames: Set<String> = ["scopedFieldKeyboard", "canFocusScopedField", "scopedFieldFocus"]
let focusModeledDeclarations: Set<String> = [
    "allowed", "canFocusScopedField", "hint", "settingsOpen", "overlayShown", "drawerOpen",
    "menusOpen", "windowPickerPresented", "confirmDisconnect", "pictureReady", "tour",
    "tourHandoff", "tourFileClaim", "composerTarget", "scenePhase", "scopedFieldKeyboard",
    "scopedFieldFocus",
]
let expectedFocusPlaces = [
    "- scopedFieldKeyboard",
    "body scopedFieldKeyboard",
    "body canFocusScopedField",
    "body scopedFieldFocus",
    "body canFocusScopedField",
    "body scopedFieldKeyboard",
    "body scopedFieldFocus",
    "body scopedFieldFocus",
    "body scopedFieldKeyboard",
    "body canFocusScopedField",
    "body scopedFieldKeyboard",
    "body scopedFieldFocus",
    "body scopedFieldFocus",
    "body scopedFieldKeyboard",
    "body canFocusScopedField",
    "- canFocusScopedField",
    "keyboardTakers scopedFieldKeyboard",
    "keyboardTakers canFocusScopedField",
    "toggleStreamKeyboard canFocusScopedField",
    "toggleStreamKeyboard scopedFieldKeyboard",
    "toggleStreamKeyboard canFocusScopedField",
    "toggleStreamKeyboard scopedFieldKeyboard",
    "tourBusy scopedFieldKeyboard",
    "startTour scopedFieldKeyboard",
    "replayTour scopedFieldKeyboard",
    "portrait scopedFieldKeyboard",
    "streamHoldsKeyboard scopedFieldKeyboard",
    "revealScopedEditor scopedFieldKeyboard",
    "revealScopedEditor scopedFieldFocus",
    "scopedHeader scopedFieldKeyboard",
    "scopedHeader scopedFieldKeyboard",
    "prepareMacTerminalInput scopedFieldKeyboard",
    "scopedViewer scopedFieldKeyboard",
    "scopedLaptopControls scopedFieldKeyboard",
    "scopedLaptopControls scopedFieldKeyboard",
    "scopedPictureContent scopedFieldFocus",
    "- scopedFieldKeyboard",
    "actions scopedFieldKeyboard",
    "actions scopedFieldKeyboard",
]
let expectedFocusDeclarations = [
    "- var drawerOpen",
    "- var scopedFieldKeyboard",
    "- var composerTarget",
    "- var windowPickerPresented",
    "- var confirmDisconnect",
    "- var settingsOpen",
    "- var menusOpen",
    "- var scenePhase",
    "- var tour",
    "- var tourHandoff",
    "body let hint",
    "body let scenePhase",
    "body closure allowed",
    "body closure hint",
    "streamViewportUpdates closure allowed",
    "accessibilityDump let hint",
    "- var overlayShown",
    "- var canFocusScopedField",
    "- var pictureReady",
    "- var tourFileClaim",
    "- let scopedFieldKeyboard",
    "- let scenePhase",
    "- var scenePhase",
    "- var drawerOpen",
    "- let settingsOpen",
    "- var drawerOpen",
]

func rejectFocus() {
    focusFlowError = "unrecognized control flow in body; update the check"
}

func boolPropertyBody(_ tokens: [SwiftSourceToken], _ name: String) -> String? {
    guard let at = swiftFindUnique(tokens, ["var", name, ":", "Bool", "{"]) else { return nil }
    let open = at + 4
    guard let close = swiftMatchingClose(tokens, open: open), close > open + 1 else { return nil }
    return swiftJoined(tokens[(open + 1)..<close])
}

func takeFocusLine(_ tokens: [SwiftSourceToken], _ index: inout Int) -> [String] {
    var out: [String] = []
    while index < tokens.count, tokens[index].text != "\n" {
        out.append(tokens[index].text)
        index += 1
    }
    return out
}

func foldFocusMaps(_ tokens: [String]) -> [String]? {
    if tokens.contains(focusHintMark) { return nil }
    var out: [String] = []
    var i = 0
    while i < tokens.count {
        if tokens[i...].starts(with: focusMapFocus) {
            out.append(focusHintMark)
            i += focusMapFocus.count
            continue
        }
        if tokens[i...].starts(with: focusMapHint) {
            out.append(focusHintMark)
            i += focusMapHint.count
            continue
        }
        out.append(tokens[i])
        i += 1
    }
    return out
}

func focusIdent(_ text: String) -> Bool {
    guard let first = text.first, first.isLetter || first == "_" || first == "$" else { return false }
    return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
}

struct FocusHoleParser {
    var tokens: [String]
    var bound: Set<String>
    var i = 0
    mutating func peek() -> String? { i < tokens.count ? tokens[i] : nil }
    mutating func pop() -> String? {
        guard i < tokens.count else { return nil }
        let text = tokens[i]
        i += 1
        return text
    }
    mutating func parse() -> FExpr? {
        guard let expr = parseOr(), i == tokens.count else { return nil }
        return expr
    }
    mutating func parseOr() -> FExpr? {
        guard var left = parseAnd() else { return nil }
        while peek() == "||" {
            _ = pop()
            guard let right = parseAnd() else { return nil }
            left = .binary("||", left, right)
        }
        return left
    }
    mutating func parseAnd() -> FExpr? {
        guard var left = parseCmp() else { return nil }
        while peek() == "&&" {
            _ = pop()
            guard let right = parseCmp() else { return nil }
            left = .binary("&&", left, right)
        }
        return left
    }
    mutating func parseCmp() -> FExpr? {
        guard var left = parseUnary() else { return nil }
        if peek() == "==" || peek() == "!=" {
            let op = pop()!
            guard let right = parseUnary() else { return nil }
            left = .binary(op, left, right)
        }
        return left
    }
    mutating func parseUnary() -> FExpr? {
        if peek() == "!" {
            _ = pop()
            guard let inner = parseUnary() else { return nil }
            return .not(inner)
        }
        return parsePrimary()
    }
    mutating func parsePrimary() -> FExpr? {
        if peek() == "(" {
            _ = pop()
            guard let inner = parseOr(), pop() == ")" else { return nil }
            return inner
        }
        if peek() == focusHintMark {
            _ = pop()
            return .known(.hint)
        }
        guard let name = parseName() else { return nil }
        if name == "canFocusScopedField" { return .known(.permission) }
        if name == "allowed" {
            guard bound.contains("allowed") else { return nil }
            return .known(.permission)
        }
        guard focusHoleNames.contains(name) else { return nil }
        return .id(name)
    }
    mutating func parseName() -> String? {
        guard let first = peek() else { return nil }
        if first == "." {
            _ = pop()
            guard let part = peek(), focusIdent(part) else { return nil }
            _ = pop()
            return "." + part
        }
        guard focusIdent(first) else { return nil }
        _ = pop()
        var name = first
        while peek() == "." {
            let saved = i
            _ = pop()
            guard let part = peek(), focusIdent(part) else { i = saved; break }
            _ = pop()
            name += "." + part
        }
        return name
    }
}

func parseFocusHole(_ tokens: [String], _ bound: Set<String>) -> FExpr? {
    guard let folded = foldFocusMaps(tokens) else { return nil }
    if folded.contains(where: { $0.hasPrefix("#") }) { return nil }
    var parser = FocusHoleParser(tokens: folded, bound: bound)
    return parser.parse()
}

func focusHoleAllowed(_ live: [String], _ shipped: [String], _ bound: Set<String>) -> Bool {
    if live == shipped { return true }
    return parseFocusHole(live, bound) != nil
}

func matchFocusSpan(_ live: [SwiftSourceToken], _ shipped: [SwiftSourceToken]) -> (predicate: [String], hint: [String])? {
    var i = 0
    var j = 0
    var holes: [[String]] = []
    while i < live.count || j < shipped.count {
        if j + 1 < shipped.count, shipped[j].text == "scopedFieldKeyboard", shipped[j + 1].text == "=" {
            guard i + 1 < live.count, live[i].text == "scopedFieldKeyboard", live[i + 1].text == "=" else { return nil }
            i += 2
            j += 2
            let liveRHS = takeFocusLine(live, &i)
            let shipRHS = takeFocusLine(shipped, &j)
            if shipRHS.contains("map") {
                let bound: Set<String> = holes.isEmpty ? ["allowed"] : ["hint"]
                guard focusHoleAllowed(liveRHS, shipRHS, bound) else { return nil }
                holes.append(liveRHS)
            } else if liveRHS != shipRHS {
                return nil
            }
            continue
        }
        guard i < live.count, j < shipped.count, live[i].text == shipped[j].text else { return nil }
        i += 1
        j += 1
    }
    guard holes.count == 2 else { return nil }
    return (holes[0], holes[1])
}

func focusRegistration(_ tokens: [SwiftSourceToken], _ i: Int) -> String? {
    let arg = Array(tokens[(i + 5)..<min(i + 12, tokens.count)]).map(\.text)
    let focus = arg.starts(with: ["canFocusScopedField"]) || arg.starts(with: ["client", ".", "scopedFieldFocus"])
    guard focus else { return nil }
    let member = swiftMemberBody(tokens, containing: i)?.name ?? "-"
    var j = i + 3
    var parts = [member]
    var depth = 0
    var seen = false
    while j < tokens.count && j < i + 30 {
        let text = tokens[j].text
        parts.append(text)
        if text == "{" { seen = true; depth += 1 }
        else if text == "}" { depth -= 1 }
        if seen, text == "in", depth == 1 { break }
        j += 1
    }
    return parts.joined(separator: " ")
}

func focusRegistrations(_ tokens: [SwiftSourceToken]) -> [String] {
    swiftFindAll(tokens, [".", "onChange", "(", "of", ":"]).compactMap { focusRegistration(tokens, $0) }
}

func focusWrites(_ tokens: [SwiftSourceToken]) -> [String] {
    var out: [String] = []
    var holes = 0
    var i = 0
    while i < tokens.count {
        if tokens[i].text == "scopedFieldKeyboard", i + 1 < tokens.count {
            let member = swiftMemberBody(tokens, containing: i)?.name ?? "-"
            if tokens[i + 1].text == "=" {
                var j = i + 2
                var rhs: [String] = []
                while j < tokens.count, tokens[j].text != "\n" {
                    rhs.append(tokens[j].text)
                    j += 1
                }
                if member == "body", holes < 2, rhs.contains("map") {
                    holes += 1
                    out.append("body hole")
                } else {
                    out.append(member + " = " + rhs.joined(separator: " "))
                }
                i = j
                continue
            }
            if i + 2 < tokens.count, tokens[i + 1].text == ".", tokens[i + 2].text == "toggle" {
                out.append(member + " toggle")
                i += 3
                continue
            }
        }
        i += 1
    }
    return out
}

func focusUseAfter(_ tokens: [SwiftSourceToken], _ from: Int, _ through: Int) -> Bool {
    var i = from
    let limit = min(through, tokens.count - 1)
    while i <= limit {
        if tokens[i].text == "scopedFieldKeyboard", i + 1 <= limit {
            if tokens[i + 1].text == "=" || (i + 2 <= limit && tokens[i + 1].text == "." && tokens[i + 2].text == "toggle") {
                return true
            }
        }
        if i + 8 <= limit, focusRegistration(tokens, i) != nil,
           tokens[i].text == ".", tokens[i + 1].text == "onChange" {
            return true
        }
        i += 1
    }
    return false
}

func evalFocusHole(_ rhs: [String], _ scene: FocusScene, _ bound: Set<String>) -> Bool? {
    guard let expr = parseFocusHole(rhs, bound), case .flag(let value)? = fEval(expr, scene) else { return nil }
    return value
}

func productionFocus(_ source: String, _ scene: FocusScene) -> (Bool, Bool)? {
    focusFlowError = ""
    let tokens = swiftSourceTokens(source)
    guard let rule = boolPropertyBody(tokens, "canFocusScopedField"),
          let owns = boolPropertyBody(tokens, "tourOwnsInput"),
          let predicate = swiftFindUnique(tokens, focusPredicateAnchor),
          let hint = swiftFindUnique(tokens, focusHintAnchor),
          let member = swiftMemberBody(tokens, containing: predicate),
          member.name == "body",
          let hintMember = swiftMemberBody(tokens, containing: hint),
          hintMember.name == "body",
          let hintClose = swiftMatchingClose(tokens, open: hint + 9),
          hintClose <= member.close,
          let shippedText = try? String(contentsOfFile: "Tests/checks/tour/shipped-regions/body-through-hint.swift", encoding: .utf8) else {
        rejectFocus()
        if focusFlowError != focusFlowReported {
            focusFlowReported = focusFlowError
            print(focusFlowError)
        }
        return nil
    }
    let span = Array(tokens[member.open...hintClose])
    let shipped = swiftSourceTokens(shippedText)
    guard let holes = matchFocusSpan(span, shipped),
          !focusUseAfter(tokens, hintClose + 1, member.close),
          focusRegistrations(tokens) == expectedFocusRegistrations,
          focusWrites(tokens) == expectedFocusWrites,
          swiftConditionalLines(tokens, open: member.open, close: member.close).isEmpty,
          swiftNamePlaces(tokens, focusWatchedNames) == expectedFocusPlaces,
          swiftDeclarations(tokens, focusModeledDeclarations) == expectedFocusDeclarations else {
        rejectFocus()
        if focusFlowError != focusFlowReported {
            focusFlowReported = focusFlowError
            print(focusFlowError)
        }
        return nil
    }
    let expanded = replaceIdent(rule, "tourOwnsInput", with: "(\(owns))")
    guard let allowed = fEvalBool(expanded, scene) else {
        rejectFocus()
        if focusFlowError != focusFlowReported {
            focusFlowReported = focusFlowError
            print(focusFlowError)
        }
        return nil
    }
    var asking = scene
    asking.allowed = allowed
    guard let fromPredicate = evalFocusHole(holes.predicate, asking, ["allowed"]),
          let fromHint = evalFocusHole(holes.hint, asking, ["hint"]) else {
        rejectFocus()
        if focusFlowError != focusFlowReported {
            focusFlowReported = focusFlowError
            print(focusFlowError)
        }
        return nil
    }
    return (fromPredicate, fromHint)
}


// The scoped viewer has its own copy and anchors, with the v3 steps, memory and actions.
do {
    let connection = NSObject()
    let otherConnection = NSObject()
    let owner = ObjectIdentifier(connection)
    let picture = ScopedTourPicture(owner: owner, window: 17, grantedScope: "share-a", pictureScope: "share-a")!
    let start = TourPictureStart(time: 10, owner: picture)
    let at = start.availableAt(scoped: true, current: picture)
    let ready = moment(now: 11, picture: at, voiceOver: true)
    let run = TourPolicy.replay(F, voiceOver: true, scoped: true)!
    check(TourPolicy.automatic(ready, F, fresh, scoped: true) == .show(sidewaysSteps)
          && TourPolicy.automatic(moment(now: 10.5, picture: at), F, fresh, scoped: true) == .wait(until: 11)
          && TourPolicy.automatic(moment(now: 11, picture: at, busy: true), F, fresh, scoped: true) == .pass(.busy),
          "the scoped prompt uses the admitted picture and the idle beat, after onboarding and other controls")
    check(run.steps == sidewaysSteps && TourPolicy.carry(run, to: P, voiceOver: false, memory: fresh, scoped: true) == run
          && TourPolicy.replay(F, voiceOver: true, from: .whatsNew, scoped: true) == TourPolicy.whatsNewRun
          && TourPolicy.automatic(ready, F, v2Skipped, scoped: true) == .show([.whatsNew]),
          "scoped replay, fold changes and skipped basics use the same v3 topic and memory semantics")
    let changed = [
        nil,
        ScopedTourPicture(owner: owner, window: 17, grantedScope: "share-b", pictureScope: "share-a"),
        ScopedTourPicture(owner: owner, window: 18, grantedScope: "share-a", pictureScope: "share-a"),
        ScopedTourPicture(owner: ObjectIdentifier(otherConnection), window: 17, grantedScope: "share-a", pictureScope: "share-a")
    ]
    check(changed.allSatisfy {
        let staleTime = start.availableAt(scoped: true, current: $0)
        return TourPolicy.automatic(moment(now: 20, picture: staleTime), F, fresh, scoped: true) == .wait(until: nil)
    } && changed[1] == nil && ScopedTourPicture(owner: owner, window: 17, grantedScope: nil, pictureScope: nil) == nil,
          "no prompt before a granted frame or after revocation, window replacement or reconnect using an old timestamp")

    let sessionMenu = AppShareSurfaces.visible(AppShareSurfaces.sessionMore, caps: ["window", "windowPicker"])
    let labels = Set(sessionMenu.map(\.label))
    let controls = TourPolicy.scopedCopy(.bar, chooseApp: true, trackpadShown: false).rows.flatMap(\.spans).filter(\.strong).map(\.text)
    check(Set(controls).isSubset(of: labels) && controls.contains("Choose App")
          && !TourPolicy.scopedCopy(.bar, chooseApp: false, trackpadShown: false).rows.contains { $0.text.contains("Choose App") }
          && TourPolicy.scopedCopy(.whatsNew, chooseApp: true, trackpadShown: false).rows.first?.spans.first?.text == "Show Trackpad"
          && TourPolicy.scopedCopy(.whatsNew, chooseApp: true, trackpadShown: true).rows.first?.spans.first?.text == "Hide Trackpad",
          "scoped copy uses actual menu labels and names the chooser only while offered")
    check(TourPolicy.targets(.touch, F, scoped: true) == [.stream]
          && [.bar, .settings, .whatsNew].allSatisfy { TourPolicy.targets($0, F, scoped: true) == [.sessionControls] }
          && run.steps.allSatisfy { !TourPolicy.scopedCopy($0, chooseApp: true, trackpadShown: false).rows.contains { $0.text.contains("Desktop") } },
          "scoped cards coach the real window and menu, without whole-desktop actions")
    let header = CGRect(x: 330, y: 5, width: 44, height: 44)
    let top = TourPolicy.place(card: CGSize(width: 360, height: 160), targets: header, isStream: false,
                               screen: CGSize(width: 393, height: 793), layout: F,
                               stream: CGRect(x: 0, y: 56, width: 393, height: 700), bottomInset: 0, topAnchor: true)
    check(top.tail?.edge == .up && top.card.minY == header.maxY + TourPolicy.gap,
          "scoped phone header cards point up to the actual menu from below")

    let stream = try String(contentsOfFile: "iOSClient/StreamScreen.swift", encoding: .utf8)
    let client = try String(contentsOfFile: "iOSClient/StreamClient.swift", encoding: .utf8)
    let settings = try String(contentsOfFile: "iOSClient/HostSettingsPanel.swift", encoding: .utf8)
    let host = try String(contentsOfFile: "Sources/SillMenuBar/AppModel.swift", encoding: .utf8)
    let menu = stream.components(separatedBy: "private func sessionControls(label:").last!
        .components(separatedBy: "private var identity:").first!
    let about = settings.components(separatedBy: "private var devicePart:").last!
        .components(separatedBy: "private func settingsHeading").first!
    let pictureGate = client.components(separatedBy: "var scopedTourPicture:").last!
        .components(separatedBy: "@Published private(set) var scopedFrameRate:").first!
    check(host.contains("usesScopedWindows = !CommandLine.arguments.contains(\"--synthetic\")")
          && host.contains("scopedWindowMode: Self.usesScopedWindows")
          && labels.contains("Settings") && menu.contains(".tourTarget(.sessionControls)")
          && menu.contains("action: settings") && stream.contains("settings: { setSettings(true) }")
          && stream.contains("takeTour: takeTour, whatsNew: showWhatsNew, tourAvailable: !tourUnavailable")
          && about.contains("settingsHeading(\"About\")\n        tour\n            .disabled(!tourAvailable)")
          && settings.contains("action: takeTour") && settings.contains("action: whatsNew"),
          "shipping Session controls opens Settings with both active tour rows under About")
    check(pictureGate.contains("pairedMacIsCurrent") && pictureGate.contains("connection.state == .ready")
          && pictureGate.contains("grantedScope: scopedWindowSwitch") && pictureGate.contains("pictureScope: scopedPictureScope")
          && stream.contains("guard client.connection === connection, sameSession(session), client.active == source")
          && stream.contains("scopedTourPicture == owner, !settingsOpen, !tourUnavailable, !sessionModalOpen")
          && stream.contains("tourKeyboardAfter = !usesScopedViewer && keyboard"),
          "the live tour is tied to the paired frame and Settings replay cannot cross into a different share")

    // The attached keyboard stays released across both manual handoffs and returns when they end.
    let replay = stream.components(separatedBy: "private func replayTour(from").last!
        .components(separatedBy: "private func cancelTourHandoff").first!
    let openSettings = stream.components(separatedBy: "private func tourOpenSettings()").last!
        .components(separatedBy: "private func tourCardChanged").first!
    for step: TourTopic? in [nil, .whatsNew] {
        var keyboard = HardwareKeyboardPolicy(attached: true)
        _ = keyboard.joined()
        _ = keyboard.became(automatic: true)
        let released = keyboard.takers([.settings])
        keyboard.resigned()

        let beforeClose = keyboard.takers([.settings, .tour])
        let afterClose = keyboard.takers([.tour])
        let run = TourPolicy.replay(P, voiceOver: false, from: step)
        let afterCard = keyboard.takers([.tour])
        let returningToSettings = keyboard.takers(step == .whatsNew ? [.settings] : [])
        let restored = step == .whatsNew ? keyboard.takers([]) : returningToSettings
        check(released == [.letGo] && beforeClose.isEmpty && afterClose.isEmpty && afterCard.isEmpty
              && run?.at == (step ?? .touch)
              && (step != .whatsNew || returningToSettings.isEmpty)
              && restored == [.take(automatic: true)], "attached keyboard is released through the \(step?.rawValue ?? "Basics") handoff")
    }
    var software = HardwareKeyboardPolicy()
    _ = software.joined()
    _ = software.takers([.tour])
    let backToSettings = software.takers([.settings])
    check(backToSettings.isEmpty && software.shown(true) == [.take(automatic: false)]
          && openSettings.contains("setSettings(true)\n        endTour()\n        keyboardBeforeSettings = keyboard"),
          "Open Settings preserves the software keyboard for Done without taking it during handoff")
    check(stream.contains("private func takeTour() {\n        replayTour()")
          && stream.contains("replayTour(from: .whatsNew)")
          && stream.contains("private var tourOwnsInput: Bool { tourHandoff != nil || tour != nil || tourFileClaim != nil }")
          && stream.contains("if tourOwnsInput { takers.insert(.tour) }")
          && stream.contains(".allowsHitTesting(!overlayShown && !tourOwnsInput && !settingsOpen")
          && replay.contains("guard !Task.isCancelled else { return }\n            defer {\n                tourFileConsentID = tourFileClaim\n                tourHandoff = nil")
          && replay.contains("overlay.update(takers: keyboardTakers)\n        overlay.setKeyboard(shown: false)\n        client.inputPaused = true\n        closeSettings(.tour)")
          && client.contains("guard !inputPaused, fileReceiver.export == nil else { return }"),
          "live replay claims the keyboard and disables stream input before Settings closes")
    check(stream.contains("if fileReceiver.state != .idle || fileReceiver.export != nil { return true }\n        if usesScopedViewer")
          && stream.contains("if fileReceiver.state != .idle, !sessionModalOpen, scenePhase == .active, !settingsOpen, client.lockWhy == nil")
          && stream.contains("if unavailable {\n                cancelTourHandoff()\n                if tour != nil { endTour() }")
          && stream.contains("keyboardBeforeSettings && fileReceiver.state == .idle")
          && stream.contains("let canRestoreKeyboard = !usesScopedViewer && tourOwner == nil && !tourUnavailable"),
          "an incoming file interrupts a pending or visible tour in either viewer and suppresses software-keyboard restoration")

    func focusDecision(settingsOpen: Bool, tourOnScreen: Bool, fileClaim: UUID?, handoff: Bool = false,
                       hintShown: Bool = true, composer: Bool = false) -> (Bool, Bool)? {
        productionFocus(stream, FocusScene(settingsOpen: settingsOpen, tourOnScreen: tourOnScreen,
                                            fileClaim: fileClaim != nil, hintShown: hintShown,
                                            composer: composer, tourHandoff: handoff))
    }
    let firstOffer = UUID()
    let phases: [(name: String, settingsOpen: Bool, tourOnScreen: Bool, takers: Set<HardwareKeyboardPolicy.Taker>)] = [
        ("Settings close", true, false, [.settings, .tour]),
        ("visible card", false, true, [.tour]),
    ]
    for phase in phases {
        var keyboard = HardwareKeyboardPolicy(attached: true)
        _ = keyboard.joined()
        _ = keyboard.became(automatic: true)
        _ = keyboard.takers([.tour])
        keyboard.resigned()

        let original = TourPolicy.fileConsentClaim(offer: firstOffer, retained: nil, interruptingTour: true)
        let pending = TourPolicy.fileConsentClaim(offer: firstOffer, retained: original, interruptingTour: false)
        let commands = keyboard.takers(phase.takers)
        check(pending == firstOffer && commands.isEmpty,
              "\(phase.name): a file consent card keeps the hardware responder from returning to the stream")
        check(focusDecision(settingsOpen: phase.settingsOpen, tourOnScreen: phase.tourOnScreen, fileClaim: nil).map { denied in !denied.0 && !denied.1 } == true,
              "\(phase.name): a focused scoped field cannot request the software keyboard during file consent")
        let decided = TourPolicy.fileConsentClaim(offer: nil, retained: pending, interruptingTour: false)
        check(decided == nil && keyboard.takers([]) == [.take(automatic: true)],
              "\(phase.name): a consent decision releases the inherited keyboard claim")
    }
    check(focusDecision(settingsOpen: false, tourOnScreen: false, fileClaim: firstOffer).map { denied in !denied.0 && !denied.1 } == true,
          "a file consent claim keeps the scoped field from requesting focus")
    check(focusDecision(settingsOpen: false, tourOnScreen: false, fileClaim: nil).map { asked in asked.0 && asked.1 } == true,
          "the scoped field requests focus once Settings and the tour have both released it")
    check(focusDecision(settingsOpen: true, tourOnScreen: false, fileClaim: nil, hintShown: false).map { denied in !denied.0 && !denied.1 } == true,
          "a clearing hint while focus is denied does not request the keyboard")
    check(focusDecision(settingsOpen: false, tourOnScreen: false, fileClaim: nil, composer: true).map { denied in !denied.0 && !denied.1 } == true,
          "an active composer with a focused hint does not request the keyboard")
    check(focusDecision(settingsOpen: false, tourOnScreen: false, fileClaim: nil, handoff: true).map { denied in !denied.0 && !denied.1 } == true,
          "after Settings closes and before the card appears, an active handoff keeps the scoped field from requesting the keyboard")
    check(TourPolicy.fileConsentClaim(offer: UUID(), retained: firstOffer, interruptingTour: false) == nil,
          "an unrelated file offer cannot inherit a completed tour's claim")
    check(stream.contains("private var tourPausesInput: Bool { tourHandoff != nil || tourOnScreen || tourFileClaim != nil }")
          && stream.contains("if tourOwnsInput { takers.insert(.tour) }")
          && stream.contains("private func cancelTourHandoff() {\n        tourFileConsentID = tourFileClaim")
          && stream.contains("private func endTour() {\n        tourFileConsentID = tourFileClaim")
          && stream.contains("canFocusScopedField: Bool {")
          && stream.contains("&& !overlayShown && !tourOwnsInput && !drawerOpen")
          && client.contains("guard !inputPaused, fileReceiver.export == nil else { return }"),
          "live file interruption transfers both keyboard and transport fences before removing the tour")
}

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
