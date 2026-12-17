// Away from home on the host (docs/remote-bundle-plan.md §5, the rules under H7–H9 and H13):
// HostConfig's away pair, DeviceSettings' view of it and AwayPolicy, compiled as one module with
// StreamProtocol's HostSettings.swift (build.sh strips `import StreamProtocol`):
//
//   Tests/checks/away-quality/build.sh . .build/checks/away-quality/check && .build/checks/away-quality/check
//
// What it checks: `standard` starts away at Low · Standard; `validated()` bounds the away pair as the
// home one; `changes(to:)` names the away pair's changes as the log does ("away bitrate 4 → 15 Mbps
// per 60 fps", "away points → Retina"); `effective(away:)`; a device's state shows the pair its
// connection controls, and a change from away lands on the away pair and never on the home one, the
// rest as at home; the whitelist is the same from both routes; who counts as away; when the away
// quality is the target (and that the flag stays with nobody connected); and the two lines. Also
// HostConfig's other defaults: Share clipboard, Send Audio, and Sill.app's `app` (the CLI's
// `standard` with the virtual display on); and Direct Wireless, a paired device's alone at home
// (`accepted`'s `paired`, and `DeviceSettings.paired`: the security scan's finding 8, 2026-10-29).
import CoreGraphics
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL") \(what)")
    if !ok { failures += 1 }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) { check(a == b, "\(what): \(a)" + (a == b ? "" : " (want \(b))")) }

let standard = HostConfig.standard

// MARK: HostConfig

eq(standard.awayBitrate, 4_000_000, "standard: away at Low")
eq(standard.awayCaptureScale, 1, "standard: away at Standard")
eq(standard.bitrate, 15_000_000, "standard: home at Balanced, as before")
eq(standard.captureScale, 2, "standard: home at Retina, as before")
check(standard.validated() == standard, "standard is valid as it is")
let scoped = HostConfig.scopedApp.effective(away: true)
check(scoped.captureScale == 2 && scoped.bitrate == 15_000_000,
      "AppShare single-window defaults preserve Retina text on remote sessions")

do {
    var c = standard
    c.awayBitrate = 0; c.awayCaptureScale = 0
    eq(c.validated().awayBitrate, 1_000_000, "validated: an away bitrate under 1 Mbps is 1 Mbps")
    eq(c.validated().awayCaptureScale, 1, "validated: an away scale of 0 is Standard")
    c.awayBitrate = 250_000_000; c.awayCaptureScale = 3
    eq(c.validated().awayBitrate, 200_000_000, "validated: an away bitrate over 200 Mbps is 200 Mbps")
    eq(c.validated().awayCaptureScale, 2, "validated: an away scale of 3 is Retina")
    c.awayBitrate = 12_345_678; c.awayCaptureScale = 1.5
    eq(c.validated().awayBitrate, 12_345_678, "validated: a hand-set away bitrate inside the bounds stays")
    eq(c.validated().awayCaptureScale, 1.5, "validated: 1.5 stays 1.5 (a scale between the menu's pair)")
    c.awayCaptureScale = 1.49
    eq(c.validated().awayCaptureScale, 1.49, "validated: 1.49 stays 1.49")
    c.captureScale = .nan; c.awayCaptureScale = .nan
    eq(c.validated().captureScale, 1, "validated: a NaN scale is Standard")
    eq(c.validated().awayCaptureScale, 1, "validated: a NaN away scale too")
    // The two pairs are bounded apart: one never borrows the other's value.
    c = standard
    c.captureScale = 1; c.awayCaptureScale = 2
    eq(c.validated().captureScale, 1, "validated: the home scale is its own")
    eq(c.validated().awayCaptureScale, 2, "validated: the away scale is its own")
    c.bitrate = 250_000_000; c.awayBitrate = 4_000_000
    eq(c.validated().awayBitrate, 4_000_000, "validated: the away bitrate is its own")
}

do {
    var to = standard
    to.awayBitrate = 15_000_000
    eq(standard.changes(to: to), "away bitrate 4 → 15 Mbps per 60 fps", "changes: the away bitrate")
    to = standard
    to.awayCaptureScale = 2
    eq(standard.changes(to: to), "away points → Retina", "changes: the away scale")
    var from = standard
    from.awayBitrate = 15_000_000
    to = from
    to.awayBitrate = 8_000_000; to.awayCaptureScale = 2
    eq(from.changes(to: to), "away bitrate 15 → 8 Mbps per 60 fps, away points → Retina", "changes: both (H9's line)")
    to = standard
    to.bitrate = 8_000_000; to.captureScale = 1; to.awayBitrate = 15_000_000; to.awayCaptureScale = 2
    eq(standard.changes(to: to), "bitrate 15 → 8 Mbps per 60 fps, Retina → points, away bitrate 4 → 15 Mbps per 60 fps, away points → Retina",
       "changes: the home pair, then the away pair")
    to = standard
    to.awayBitrate = 8_500_000
    eq(standard.changes(to: to), "away bitrate 4 → 8.5 Mbps per 60 fps", "changes: a bitrate that is not whole megabits")
}

do {
    var c = standard
    c.bitrate = 40_000_000; c.captureScale = 2
    check(c.effective(away: true) == (4_000_000, 1), "effective(away: true) is the away pair")
    check(c.effective(away: false) == (40_000_000, 2), "effective(away: false) is the home pair")
}

// Share clipboard with devices (docs/clipboard-plan.md), HostConfig's other knob since: on in
// `standard`, named in the log's line, and the Mac's alone, so no change a device sends moves it.
do {
    check(standard.shareClipboard, "standard: Share clipboard with devices on")
    var off = standard
    off.shareClipboard = false
    eq(standard.changes(to: off), "share clipboard on → off", "changes: the clipboard's switch")
    eq(off.changes(to: standard), "share clipboard off → on", "changes: and back")
    check(!off.validated().shareClipboard && standard.validated().shareClipboard, "validated keeps it either way")
    let made = HostConfig(maxFPS: 60, captureScale: 1, bitrate: 8_000_000, awayBitrate: 4_000_000, awayCaptureScale: 1, prioritizeSpeed: false,
                          virtualDisplay: false, directWireless: false, remoteAccess: false, remotePort: 7455, internetAccess: false,
                          requirePairing: true, shareClipboard: false, sendAudio: false, offConsoleView: false,
                          lockAfterSession: false, lockSleepsDisplay: true, lockOnlyAfterAway: false)
    check(!made.shareClipboard, "a HostConfig made with it off has it off (as Sill.app's settings make one)")
    let all = HostSettingsChange(token: 1, maxFPS: 60, bitrate: 25_000_000, captureScale: 1, prioritizeSpeed: true, virtualDisplay: true,
                                 directWireless: true)
    check(!off.applying(all).shareClipboard && !off.applyingAway(all).shareClipboard
          && standard.applying(all).shareClipboard && standard.applyingAway(all).shareClipboard,
          "a device's change never moves it, at home or away")
}

// Use iPhone and iPad microphones (docs/microphone-plan.md §3.3), the Mac's alone: off in `standard` and `app`,
// named in the log's line, kept by `validated`, and never moved by a device's change.
do {
    check(!standard.deviceMicrophone && !HostConfig.app.deviceMicrophone, "standard and app: device microphones off")
    var on = standard
    on.deviceMicrophone = true
    eq(standard.changes(to: on), "device microphones off → on", "changes: the device microphones' switch")
    eq(on.changes(to: standard), "device microphones on → off", "changes: and back")
    check(on.validated().deviceMicrophone && !standard.validated().deviceMicrophone, "validated keeps it either way")
    let made = HostConfig(maxFPS: 60, captureScale: 1, bitrate: 8_000_000, awayBitrate: 4_000_000, awayCaptureScale: 1, prioritizeSpeed: false,
                          virtualDisplay: false, directWireless: false, remoteAccess: false, remotePort: 7455, internetAccess: false,
                          requirePairing: true, shareClipboard: true, sendAudio: false, offConsoleView: false,
                          lockAfterSession: false, lockSleepsDisplay: true, lockOnlyAfterAway: false, deviceMicrophone: true)
    check(made.deviceMicrophone, "a HostConfig made with it on has it on (as Sill.app's settings make one)")
    let all = HostSettingsChange(token: 1, maxFPS: 60, bitrate: 25_000_000, captureScale: 1, prioritizeSpeed: true, virtualDisplay: true,
                                 directWireless: true, sendAudio: true)
    check(on.applying(all).deviceMicrophone && on.applyingAway(all).deviceMicrophone && !standard.applying(all).deviceMicrophone
          && !standard.applyingAway(all).deviceMicrophone, "a device's change never moves it, at home or away")
}

// Desktop layout on compact devices, the Mac's alone: on in `standard` and `app`, named in the log's
// line, kept by `validated`, and never moved by a device's change. Off is the 1:1 scoped fit.
do {
    check(standard.desktopLayout && HostConfig.app.desktopLayout, "standard and app: desktop layout on")
    var off = standard
    off.desktopLayout = false
    eq(standard.changes(to: off), "desktop layout on → off", "changes: the desktop layout's switch")
    eq(off.changes(to: standard), "desktop layout off → on", "changes: and back")
    check(!off.validated().desktopLayout && standard.validated().desktopLayout, "validated keeps it either way")
    let made = HostConfig(maxFPS: 60, captureScale: 1, bitrate: 8_000_000, awayBitrate: 4_000_000, awayCaptureScale: 1, prioritizeSpeed: false,
                          virtualDisplay: false, directWireless: false, remoteAccess: false, remotePort: 7455, internetAccess: false,
                          requirePairing: true, shareClipboard: true, sendAudio: false, offConsoleView: false,
                          lockAfterSession: false, lockSleepsDisplay: true, lockOnlyAfterAway: false, desktopLayout: false)
    check(!made.desktopLayout && made.deviceMicrophone == false, "a HostConfig made with it off has it off")
    let all = HostSettingsChange(token: 1, maxFPS: 60, bitrate: 25_000_000, captureScale: 1, prioritizeSpeed: true, virtualDisplay: true,
                                 directWireless: true, sendAudio: true)
    check(!off.applying(all).desktopLayout && !off.applyingAway(all).desktopLayout && standard.applying(all).desktopLayout
          && standard.applyingAway(all).desktopLayout, "a device's change never moves it, at home or away")
    var others = off
    others.desktopLayout = true
    check(others == standard, "turning it off moves no other knob")
}

// Show this account while another user is on the screen (docs/off-console-plan.md, issue #316), the Mac's alone:
// off in `standard` and `app`, named in the log's line, kept by `validated`, and never moved by a device's change.
do {
    check(!standard.offConsoleView && !HostConfig.app.offConsoleView, "standard and app: the off-console view off")
    var on = standard
    on.offConsoleView = true
    eq(standard.changes(to: on), "off-console view off → on", "changes: the off-console view's switch")
    eq(on.changes(to: standard), "off-console view on → off", "changes: and back")
    check(on.validated().offConsoleView && !standard.validated().offConsoleView, "validated keeps it either way")
    let made = HostConfig(maxFPS: 60, captureScale: 1, bitrate: 8_000_000, awayBitrate: 4_000_000, awayCaptureScale: 1, prioritizeSpeed: false,
                          virtualDisplay: false, directWireless: false, remoteAccess: false, remotePort: 7455, internetAccess: false,
                          requirePairing: true, shareClipboard: true, sendAudio: false, offConsoleView: true,
                          lockAfterSession: false, lockSleepsDisplay: true, lockOnlyAfterAway: false)
    check(made.offConsoleView, "a HostConfig made with it on has it on (as Sill.app's settings make one)")
    let all = HostSettingsChange(token: 1, maxFPS: 60, bitrate: 25_000_000, captureScale: 1, prioritizeSpeed: true, virtualDisplay: true,
                                 directWireless: true)
    check(on.applying(all).offConsoleView && on.applyingAway(all).offConsoleView
          && !standard.applying(all).offConsoleView && !standard.applyingAway(all).offConsoleView,
          "a device's change never moves it, at home or away")
}

// Lock this Mac when the last device leaves (docs/privacy-mode-plan.md, part 1; #283), the Mac's alone: off in `standard`
// and `app`, named in the log's line, kept by `validated`, set by a HostConfig made with it, never moved by a device's
// change at home or away, and no other knob moved by it.
do {
    check(!standard.lockAfterSession && !HostConfig.app.lockAfterSession, "standard and app: the lock when the last device leaves off")
    var on = standard
    on.lockAfterSession = true
    eq(standard.changes(to: on), "lock when the last device leaves off → on", "changes: the lock's switch")
    eq(on.changes(to: standard), "lock when the last device leaves on → off", "changes: and back")
    check(on.validated().lockAfterSession && !standard.validated().lockAfterSession, "validated keeps it either way")
    let made = HostConfig(maxFPS: 60, captureScale: 1, bitrate: 8_000_000, awayBitrate: 4_000_000, awayCaptureScale: 1, prioritizeSpeed: false,
                          virtualDisplay: false, directWireless: false, remoteAccess: false, remotePort: 7455, internetAccess: false,
                          requirePairing: true, shareClipboard: true, sendAudio: false, offConsoleView: false, lockAfterSession: true,
                          lockSleepsDisplay: true, lockOnlyAfterAway: false)
    check(made.lockAfterSession && !made.offConsoleView, "a HostConfig made with it on has it on, and the off-console view as given")
    let all = HostSettingsChange(token: 1, maxFPS: 60, bitrate: 25_000_000, captureScale: 1, prioritizeSpeed: true, virtualDisplay: true,
                                 directWireless: true, sendAudio: true)
    check(on.applying(all).lockAfterSession && on.applyingAway(all).lockAfterSession
          && !standard.applying(all).lockAfterSession && !standard.applyingAway(all).lockAfterSession,
          "a device's change never moves it, at home or away")
    var others = on
    others.lockAfterSession = false
    check(others == standard, "turning it on moves no other knob")
}

// Its two switches (the review of PR #402: Noah's "a toggle wherever sensible"), the Mac's alone like it: Turn off its
// display too on and Only after a device away from home off in `standard` and `app` (the plan's open decisions 6 and
// 5), each named in the log's line both ways, kept by `validated` whatever the lock's switch says, set by a HostConfig
// made with it, never moved by a device's change at home or away, and moving no other knob.
do {
    check(standard.lockSleepsDisplay && HostConfig.app.lockSleepsDisplay, "standard and app: its display off with the lock")
    check(!standard.lockOnlyAfterAway && !HostConfig.app.lockOnlyAfterAway, "standard and app: every session counts, home or away")
    var lit = standard
    lit.lockSleepsDisplay = false
    eq(standard.changes(to: lit), "its display off with the lock on → off", "changes: the display's switch")
    eq(lit.changes(to: standard), "its display off with the lock off → on", "changes: and back")
    var away = standard
    away.lockOnlyAfterAway = true
    eq(standard.changes(to: away), "lock only after a device away from home off → on", "changes: the scope's switch")
    eq(away.changes(to: standard), "lock only after a device away from home on → off", "changes: and back")
    var all3 = standard
    all3.lockAfterSession = true
    all3.lockSleepsDisplay = false
    all3.lockOnlyAfterAway = true
    eq(standard.changes(to: all3),
       "lock when the last device leaves off → on, its display off with the lock on → off, lock only after a device away from home off → on",
       "changes: all three in one line, in the pane's order")
    check(!lit.validated().lockSleepsDisplay && away.validated().lockOnlyAfterAway && standard.validated().lockSleepsDisplay
          && !standard.validated().lockOnlyAfterAway, "validated keeps both either way, with the lock's switch off")
    let made = HostConfig(maxFPS: 60, captureScale: 1, bitrate: 8_000_000, awayBitrate: 4_000_000, awayCaptureScale: 1, prioritizeSpeed: false,
                          virtualDisplay: false, directWireless: false, remoteAccess: false, remotePort: 7455, internetAccess: false,
                          requirePairing: true, shareClipboard: true, sendAudio: false, offConsoleView: false, lockAfterSession: true,
                          lockSleepsDisplay: false, lockOnlyAfterAway: true)
    check(!made.lockSleepsDisplay && made.lockOnlyAfterAway && made.lockAfterSession, "a HostConfig made with them has them as given")
    let change = HostSettingsChange(token: 1, maxFPS: 60, bitrate: 25_000_000, captureScale: 1, prioritizeSpeed: true, virtualDisplay: true,
                                    directWireless: true, sendAudio: true)
    check(!lit.applying(change).lockSleepsDisplay && !lit.applyingAway(change).lockSleepsDisplay
          && standard.applying(change).lockSleepsDisplay && standard.applyingAway(change).lockSleepsDisplay,
          "a device's change never moves the display's switch, at home or away")
    check(away.applying(change).lockOnlyAfterAway && away.applyingAway(change).lockOnlyAfterAway
          && !standard.applying(change).lockOnlyAfterAway && !standard.applyingAway(change).lockOnlyAfterAway,
          "a device's change never moves the scope's switch, at home or away")
    var back = all3
    back.lockAfterSession = false
    back.lockSleepsDisplay = true
    back.lockOnlyAfterAway = false
    check(back == standard, "the three move no other knob")
}

// Sill.app's defaults (HostConfig.app, which its HostSettings registers): the CLI's with the virtual
// display and Send Audio on (Noah, 2026-10-27); the CLI keeps both off unless --virtual-display and
// --audio.
do {
    let app = HostConfig.app
    check(!standard.virtualDisplay, "standard (the CLI): the virtual display off")
    check(!standard.sendAudio, "standard (the CLI): Send Audio off")
    check(app.virtualDisplay, "app (Sill.app): the virtual display on")
    check(app.sendAudio, "app (Sill.app): Send Audio on")
    var sameButTheTwo = app
    sameButTheTwo.virtualDisplay = standard.virtualDisplay
    sameButTheTwo.sendAudio = standard.sendAudio
    check(sameButTheTwo == standard, "app is standard but for the virtual display and Send Audio")
    check(app.validated() == app, "app is valid as it is")
    eq(standard.changes(to: app), "virtual display off → on, send audio off → on", "changes: the two knobs that differ")
}

// Send Audio after an update (issue #419): an update keeps what its user had. Coming from a release
// before 0.6.0 (the update check last saw one) it is saved off, once; on 0.6.x, a fresh install, or
// with no release seen, the default stays; a saved choice always wins.
do {
    eq(HostConfig.sendAudioToSave(saved: nil, settled: false, lastReleaseSeen: "v0.5.1"), false, "from 0.5.x: saved off")
    eq(HostConfig.sendAudioToSave(saved: nil, settled: false, lastReleaseSeen: "v0.4.0"), false, "from 0.4.x: saved off")
    eq(HostConfig.sendAudioToSave(saved: nil, settled: false, lastReleaseSeen: "v0.6.0"), nil, "on 0.6.x: the default stays")
    eq(HostConfig.sendAudioToSave(saved: nil, settled: false, lastReleaseSeen: "v0.6.2"), nil, "on 0.6.2: the default stays")
    eq(HostConfig.sendAudioToSave(saved: nil, settled: false, lastReleaseSeen: "v1.0.0"), nil, "on 1.0: the default stays")
    eq(HostConfig.sendAudioToSave(saved: nil, settled: false, lastReleaseSeen: "nightly"), nil, "a nightly: the default stays")
    eq(HostConfig.sendAudioToSave(saved: nil, settled: false, lastReleaseSeen: nil), nil, "a fresh install: the default stays")
    eq(HostConfig.sendAudioToSave(saved: nil, settled: true, lastReleaseSeen: "v0.5.1"), nil, "once only: a later launch saves nothing")
    for saved in [true, false] {
        eq(HostConfig.sendAudioToSave(saved: saved, settled: false, lastReleaseSeen: "v0.5.1"), nil,
           "the user's choice (\(saved ? "on" : "off")) wins")
    }
    check(HostConfig.releaseBeforeSendAudio("0.5.9") && !HostConfig.releaseBeforeSendAudio("0.6"),
          "a tag without the v reads the same")
    check(!HostConfig.releaseBeforeSendAudio("v") && !HostConfig.releaseBeforeSendAudio(""), "no version is not before")
}

// MARK: DeviceSettings

do {
    var c = standard
    c.bitrate = 40_000_000; c.captureScale = 2; c.maxFPS = 60; c.prioritizeSpeed = true; c.directWireless = true
    let away = c.streamSettings(away: true)
    eq(away.bitrate, 4_000_000, "a device away sees the away bitrate")
    eq(away.captureScale, 1, "…and the away scale")
    let home = c.streamSettings(away: false)
    eq(home.bitrate, 40_000_000, "a device at home sees the home bitrate")
    eq(home.captureScale, 2, "…and the home scale")
    for (s, route) in [(away, "away"), (home, "home")] {
        check(s.maxFPS == 60 && s.prioritizeSpeed && !s.virtualDisplay && s.directWireless == true,
              "\(route): the other four are shared")
    }
}

do {
    var c = standard
    c.bitrate = 40_000_000; c.captureScale = 2
    let change = HostSettingsChange(token: 3, maxFPS: 60, bitrate: 15_000_000, captureScale: 2, prioritizeSpeed: true, virtualDisplay: true,
                                    directWireless: nil)
    let away = c.applyingAway(change)
    eq(away.awayBitrate, 15_000_000, "applyingAway: the bitrate lands on the away pair")
    eq(away.awayCaptureScale, 2, "applyingAway: the scale lands on the away pair")
    eq(away.bitrate, 40_000_000, "applyingAway: the home bitrate stays")
    eq(away.captureScale, 2, "applyingAway: the home scale stays")
    check(away.maxFPS == 60 && away.prioritizeSpeed && away.virtualDisplay, "applyingAway: the rest as at home")
    let home = c.applying(change)
    eq(home.bitrate, 15_000_000, "applying: the bitrate lands on the home pair")
    check(home.awayBitrate == 4_000_000 && home.awayCaptureScale == 1, "applying: the away pair stays")
    // Only a bitrate: the away scale is left alone, and the state answers in the field asked about.
    let only = c.applyingAway(HostSettingsChange(bitrate: 25_000_000))
    check(only.awayCaptureScale == 1 && only.awayBitrate == 25_000_000, "applyingAway of a bitrate alone keeps the away scale")
    eq(only.streamSettings(away: true).bitrate, 25_000_000, "…and the state a device away is sent answers with it")
    eq(only.streamSettings(away: false).bitrate, 40_000_000, "…while a device at home still sees the home bitrate")
    let scaleOnly = c.applyingAway(HostSettingsChange(captureScale: 2))
    check(scaleOnly.awayCaptureScale == 2 && scaleOnly.awayBitrate == 4_000_000 && scaleOnly.captureScale == 2,
          "applyingAway of a scale alone keeps the away bitrate and the home pair")
    var retinaAway = c
    retinaAway.awayCaptureScale = 2
    let standardPick = retinaAway.applyingAway(HostSettingsChange(captureScale: 1))
    check(standardPick.awayCaptureScale == 1 && standardPick.captureScale == 2,
          "applyingAway of Standard from Retina away keeps the home Retina")
    let empty = c.applyingAway(HostSettingsChange(token: 9))
    check(empty == c, "applyingAway of nothing changes nothing")
    let dw = c.applyingAway(HostSettingsChange(directWireless: true))
    check(dw.directWireless && dw.awayBitrate == 4_000_000, "applyingAway lays a shared field as applying does")
}

do {
    // The whitelist is the same whichever pair the change lands on. The quality fields now take any
    // value in their ranges (QualityLimits: a hand-set bitrate, a scale between the menu's pair),
    // while Direct Wireless from afar is still refused.
    let change = HostSettingsChange(bitrate: 12_000_000, captureScale: 1.5, directWireless: true)
    let (ok, refused) = DeviceSettings.accepted(change, virtualDisplayAvailable: true, fromRemote: true, paired: true, sourceScale: nil)
    check(ok.bitrate == 12_000_000 && ok.captureScale == 1.5 && ok.directWireless == nil,
          "accepted: a hand-set bitrate and 1.5 taken, Direct Wireless from afar refused")
    eq(refused.count, 1, "accepted: one refusal named")
    let (fine, none) = DeviceSettings.accepted(HostSettingsChange(bitrate: 150_000_000, captureScale: 1), virtualDisplayAvailable: false, fromRemote: true, paired: true, sourceScale: nil)
    check(fine.bitrate == 150_000_000 && fine.captureScale == 1 && none.isEmpty, "accepted: every preset and both scales from afar")
}

do {
    // Send Audio is a device's to set too, as Quality is (Noah, 2026-10-27: docs/audio-plan.md, Q8 as
    // revised; the beta's hosts refused it): a device's change of it is applied on or off, at home and
    // away, with the rest of the same change and nothing refused; it lands on the one shared value from
    // either route (`applying`, `applyingAway`), never on a quality pair; the log names it both ways;
    // and a device sees it, whichever pair its connection controls.
    // At home from an unpaired session too (a door that lets any device in): only Direct Wireless is a
    // paired device's alone (below).
    for (remote, paired) in [(false, true), (false, false), (true, true)] {
        for on in [false, true] {
            let change = HostSettingsChange(token: 4, maxFPS: 60, prioritizeSpeed: true, sendAudio: on)
            let (ok, refused) = DeviceSettings.accepted(change, virtualDisplayAvailable: true, fromRemote: remote, paired: paired, sourceScale: nil)
            check(ok.sendAudio == on && ok.maxFPS == 60 && ok.prioritizeSpeed == true,
                  "accepted: Send Audio \(on ? "on" : "off") from \(remote ? "afar" : paired ? "home" : "home, unpaired") applied, with the rest of the change")
            check(refused.isEmpty, "accepted: …and nothing refused (\(refused))")
            var from = standard
            from.sendAudio = !on
            let landed = remote ? from.applyingAway(ok) : from.applying(ok)
            check(landed.sendAudio == on && landed.bitrate == from.bitrate && landed.captureScale == from.captureScale
                  && landed.awayBitrate == from.awayBitrate && landed.awayCaptureScale == from.awayCaptureScale,
                  "\(remote ? "applyingAway" : "applying"): Send Audio \(on ? "on" : "off") lands on the shared value, neither quality pair")
        }
    }
    let (alone, none) = DeviceSettings.accepted(HostSettingsChange(token: 5, sendAudio: true), virtualDisplayAvailable: false, fromRemote: true, paired: true, sourceScale: nil)
    check(alone == HostSettingsChange(sendAudio: true) && none.isEmpty, "accepted: a change of Send Audio alone is that change, without the token, from afar too")
    var on = standard
    on.sendAudio = true
    check(!standard.sendAudio, "standard: Send Audio off")
    eq(standard.changes(to: on), "send audio off → on", "changes: Send Audio's switch, as the log names it")
    eq(on.changes(to: standard), "send audio on → off", "changes: …and off again")
    check(standard.applying(HostSettingsChange(sendAudio: true)) == on && on.applyingAway(HostSettingsChange(sendAudio: false)) == standard,
          "a device's Send Audio alone moves nothing else, at home or away")
    check(on.streamSettings(away: true).sendAudio == true && on.streamSettings(away: false).sendAudio == true
          && standard.streamSettings(away: true).sendAudio == false && standard.streamSettings(away: false).sendAudio == false,
          "a device sees the Mac's Send Audio, at home and away")
}

// MARK: AwayPolicy

do {
    // Issue #326: a relay on this Mac (a userspace Tailscale or WireGuard node, an SSH tunnel, a proxy)
    // hands the remote door a device from this Mac's own address, wherever the device is: away, as a VPN.
    // Loopback itself never reaches the remote door's routes any more (OriginPolicy.atRemoteDoor names it
    // a relay); were it to, it would be at home, as before.
    for (origin, want) in [(OriginPolicy.Origin.vpn, true), (.internet, true), (.relay, true), (.lan, false), (.loopback, false), (.direct, false)] {
        eq(AwayPolicy.isAway(remoteDoor: true, origin: origin), want, "the remote door from \(origin) is away: \(want)")
        eq(AwayPolicy.isAway(remoteDoor: false, origin: origin), false, "the home door from \(origin) is at home")
    }
}

do {
    // Direct Wireless only from a paired session at home (2026-10-29, the security scan's finding 8):
    // its key on the Mac's trust list (`paired`), and never from away (`fromRemote`, the reason named
    // first). Refused on or off, named once, and the rest of the same change applied whoever sent it.
    let fromAfar = "direct wireless (not from a remote connection)", unpaired = "direct wireless (only a paired device)"
    for remote in [false, true] {
        for paired in [false, true] {
            for dw in [nil, true, false] as [Bool?] {
                let change = HostSettingsChange(token: 7, maxFPS: 60, bitrate: 25_000_000, captureScale: 1, prioritizeSpeed: true,
                                                virtualDisplay: false, directWireless: dw, sendAudio: true)
                let (ok, refused) = DeviceSettings.accepted(change, virtualDisplayAvailable: true, fromRemote: remote, paired: paired, sourceScale: nil)
                let context = "\(remote ? "from afar" : "at home"), \(paired ? "paired" : "unpaired"), Direct Wireless \(dw.map { $0 ? "on" : "off" } ?? "absent")"
                let takes = dw != nil && !remote && paired
                eq(ok.directWireless, takes ? dw : nil, "accepted \(context): Direct Wireless \(takes ? "taken" : "not taken")")
                eq(refused, dw == nil || takes ? [] : [remote ? fromAfar : unpaired], "accepted \(context): what is refused")
                check(ok.maxFPS == 60 && ok.bitrate == 25_000_000 && ok.captureScale == 1 && ok.prioritizeSpeed == true
                      && ok.virtualDisplay == false && ok.sendAudio == true && ok.token == nil,
                      "accepted \(context): the rest of the change, whoever sent it")
            }
        }
    }
    // Whose session counts as paired: one with a key, the whole key, on the list now.
    let a = Data(repeating: 0xA1, count: 32), b = Data(repeating: 0xB2, count: 32)
    check(!DeviceSettings.paired(key: nil, trusted: [a, b]), "paired: the plain door (no key) never is")
    check(!DeviceSettings.paired(key: a, trusted: []), "paired: no trust list (a host without an identity), no key is")
    check(!DeviceSettings.paired(key: a, trusted: [b]), "paired: a key not on the list (an open door's unpaired device) is not")
    check(DeviceSettings.paired(key: a, trusted: [b, a]), "paired: a key on the list is")
    check(!DeviceSettings.paired(key: Data(a.prefix(31)), trusted: [a]) && !DeviceSettings.paired(key: a + Data([0]), trusted: [a]),
          "paired: the whole key, not a prefix of one, nor one with a byte more")
}

do {
    eq(AwayPolicy.wanted(devicesAway: [], current: true), true, "nobody connected: the flag stays on")
    eq(AwayPolicy.wanted(devicesAway: [], current: false), false, "nobody connected: the flag stays off")
    eq(AwayPolicy.wanted(devicesAway: [true], current: false), true, "one device, away: the away quality")
    eq(AwayPolicy.wanted(devicesAway: [false], current: true), false, "one device, at home: the home quality")
    eq(AwayPolicy.wanted(devicesAway: [true, true], current: false), true, "two away: the away quality")
    eq(AwayPolicy.wanted(devicesAway: [true, false], current: true), false, "one away, one at home: the home quality")
    eq(AwayPolicy.wanted(devicesAway: [false, true, true], current: true), false, "any at home brings the home quality")
}

do {
    var c = standard
    c.bitrate = 40_000_000
    eq(AwayPolicy.awayLine(c),
       "Away from home: every connected device is away; streaming at Low · Standard (4 Mbps per 60 fps, points). The home quality stays Pro · Retina.",
       "the away line")
    eq(AwayPolicy.homeLine(c, endpoint: "fe80::1c2d:3e4f:5a6b:7c8d%en0.51447"),
       "Home quality again: a device connected at home (fe80::1c2d:3e4f:5a6b:7c8d%en0.51447); streaming at Pro · Retina.",
       "the home line")
    c.awayBitrate = 25_000_000; c.awayCaptureScale = 2; c.bitrate = 12_000_000; c.captureScale = 1
    eq(AwayPolicy.awayLine(c),
       "Away from home: every connected device is away; streaming at High · Retina (25 Mbps per 60 fps, Retina). The home quality stays 12 Mbps · Standard.",
       "the away line at High · Retina, home at a hand-set 12 Mbps")
}

// A viewer's quality change beyond the Mac menu's pairs (the Quality P0): the rate is the panel's
// 24…120, the scale 1…2 and never over the source display's own, the bitrate the host's 1…200 Mbps.
// Out-of-range values are held to the nearest end; a value that names no setting is refused, and
// the rest of the change still applies.
do {
    eq(QualityLimits.heldFPS(30), 30, "quality: 30 fps is a panel rate")
    eq(QualityLimits.heldFPS(24), 24, "quality: the panel's lowest rate stays")
    eq(QualityLimits.heldFPS(0), nil, "quality: no zero rate")
    eq(QualityLimits.heldFPS(500), 120, "quality: a rate over the panel's is held to 120")
    eq(QualityLimits.heldFPS(-1), nil, "quality: no negative rate")
    eq(QualityLimits.heldScale(1.5, source: nil), 1.5, "quality: 1.5 is a scale")
    eq(QualityLimits.heldScale(9, source: nil), 2, "quality: a scale over Retina is held to 2")
    eq(QualityLimits.heldScale(2, source: 1), 1, "quality: never over the source display's own scale")
    eq(QualityLimits.heldScale(0.25, source: 2), 1, "quality: below Standard is held up to it")
    eq(QualityLimits.heldScale(0, source: 2), nil, "quality: no zero scale")
    eq(QualityLimits.heldScale(.nan, source: 2), nil, "quality: NaN is no size")
    eq(QualityLimits.heldBitrate(1_000_000), 1_000_000, "quality: the host's lowest bitrate stays")
    eq(QualityLimits.heldBitrate(500_000), 1_000_000, "quality: a bitrate under the host's is held up")
    eq(QualityLimits.heldBitrate(500_000_000), 200_000_000, "quality: … and one over it held down")
    eq(QualityLimits.heldBitrate(0), nil, "quality: no zero bitrate")
    eq(QualityLimits.maxEncoderBitrate, 400_000_000, "quality: the encoder's most is the top bitrate at 120 fps")
    eq(QualityLimits.encoderTarget(bitrate: 150_000_000, fps: 60), 150_000_000, "quality: at 60 fps the encoder's target is the knob")
    eq(QualityLimits.encoderTarget(bitrate: 150_000_000, fps: 120), 300_000_000, "quality: at 120 fps it is doubled")
    eq(QualityLimits.encoderTarget(bitrate: 200_000_000, fps: 120), 400_000_000, "quality: the top is 400 Mbps")
    let (ok, refused) = QualityLimits.held(HostSettingsChange(maxFPS: 500, bitrate: 12_000_000, captureScale: 0), sourceScale: nil)
    check(ok.maxFPS == 120 && ok.captureScale == nil && ok.bitrate == 12_000_000, "quality: each field on its own")
    eq(refused, ["capture scale 0.0"], "quality: the scale that names no size is the one refused")
    // The whitelist keeps the source's bound when the running stream knows it.
    let (near, none) = DeviceSettings.accepted(HostSettingsChange(maxFPS: 144, bitrate: 400_000_000, captureScale: 2),
                                              virtualDisplayAvailable: true, fromRemote: true, paired: true, sourceScale: 1)
    check(near.captureScale == 1 && near.maxFPS == 120 && near.bitrate == 200_000_000 && none.isEmpty,
          "accepted: at a 1x source, 2 is held to 1, and out-of-range rates held, not refused")
    let (far, why) = DeviceSettings.accepted(HostSettingsChange(captureScale: -2),
                                            virtualDisplayAvailable: true, fromRemote: true, paired: true, sourceScale: nil)
    check(far.captureScale == nil, "accepted: a negative scale names no size, so it is refused")
    eq(why, ["capture scale -2.0"], "accepted: … and named")
    var to = standard
    to.captureScale = 1.5
    eq(standard.changes(to: to), "Retina → 1.5x", "changes: a scale between the menu's pair")
    let mapped = standard.applying(HostSettingsChange(maxFPS: 90, bitrate: 12_000_000, captureScale: 1.25))
    check(mapped.maxFPS == 90 && mapped.bitrate == 12_000_000 && mapped.captureScale == 1.25,
          "applying: a rate, a bitrate and a scale between the menu's values land on the home knobs")
}

// What a quality change does to the running pipeline (LiveQuality): a bitrate goes to the live
// encoder; the rate (ScreenCaptureKit's interval cannot be updated on a running stream: it wedged
// capture on macOS 27), the size, the encoder's speed and a window's display start it again.
do {
    func running(fps: Int = 60, pipelineFPS: Int = 60, bitrate: Int = 15_000_000, captureScale: CGFloat = 2,
                 prioritizeSpeed: Bool = false, virtualDisplay: Bool = true, window: Bool = true) -> LiveQuality.Running {
        .init(fps: fps, pipelineFPS: pipelineFPS, bitrate: bitrate, captureScale: captureScale,
              prioritizeSpeed: prioritizeSpeed, virtualDisplay: virtualDisplay, window: window)
    }
    func next(fps: Int = 60, pipelineFPS: Int = 60, bitrate: Int = 15_000_000, captureScale: CGFloat = 2,
              prioritizeSpeed: Bool = false, virtualDisplay: Bool = true) -> LiveQuality.Next {
        .init(fps: fps, pipelineFPS: pipelineFPS, bitrate: bitrate, captureScale: captureScale,
              prioritizeSpeed: prioritizeSpeed, virtualDisplay: virtualDisplay)
    }
    check(LiveQuality.plan(running: running(), next: next()) == LiveQuality.Plan(), "live: no change, nothing")
    // The bitrate alone goes to the running encoder, its target the knob at the stream's rate.
    var plan = LiveQuality.plan(running: running(), next: next(bitrate: 25_000_000))
    check(plan == LiveQuality.Plan(encoderBitrate: 25_000_000), "live: bitrate alone is the encoder's target")
    check(plan.isLive && !plan.restarts, "live: … and is a live change")
    check(LiveQuality.plan(running: running(fps: 120, pipelineFPS: 120),
                           next: next(fps: 120, pipelineFPS: 120, bitrate: 25_000_000))
          == LiveQuality.Plan(encoderBitrate: 50_000_000), "live: at 120 fps the target is the knob doubled")
    check(LiveQuality.plan(running: running(fps: 30, pipelineFPS: 30),
                           next: next(fps: 30, pipelineFPS: 30, bitrate: 25_000_000))
          == LiveQuality.Plan(encoderBitrate: 12_500_000), "live: at 30 fps the target is the knob halved")
    // The rate restarts: SCStream.updateConfiguration wedged capture on macOS 27.
    plan = LiveQuality.plan(running: running(), next: next(fps: 120, pipelineFPS: 120))
    check(plan.restarts && plan.encoderBitrate == nil,
          "live: a rate change restarts (a running capture's interval is never updated)")
    check(LiveQuality.plan(running: running(), next: next(fps: 30, pipelineFPS: 30)).restarts, "live: a lower rate too")
    // Size alone: a new pipeline, never a half update.
    plan = LiveQuality.plan(running: running(), next: next(captureScale: 1))
    check(plan.restarts && plan.encoderBitrate == nil, "live: the size is a restart, with nothing half applied")
    check(LiveQuality.plan(running: running(), next: next(prioritizeSpeed: true)).restarts,
          "live: the encoder's speed is a restart")
    check(LiveQuality.plan(running: running(), next: next(virtualDisplay: false)).restarts,
          "live: a window's display is a restart")
    check(!LiveQuality.plan(running: running(window: false), next: next(virtualDisplay: false)).restarts,
          "live: the Desktop never uses the display, so its switch is no restart")
    // A flip between the home and away pairs: live while the scale is one, else a restart.
    check(LiveQuality.plan(running: running(bitrate: 4_000_000, captureScale: 1),
                           next: next(bitrate: 25_000_000, captureScale: 1))
          == LiveQuality.Plan(encoderBitrate: 25_000_000), "live: a flip of one scale is the encoder's target")
    check(LiveQuality.plan(running: running(bitrate: 4_000_000, captureScale: 1),
                           next: next(bitrate: 25_000_000, captureScale: 2)).restarts,
          "live: a flip to another scale restarts")
}

// What a scoped share's viewer is told (ScopedSettings): one approved window, so no virtual
// display switch, the Mac's running value shown read-only, and the microphone only with its grant.
do {
    var state = HostSettingsState(settings: StreamSettings(maxFPS: 120, bitrate: 15_000_000, captureScale: 2,
                                                          prioritizeSpeed: false, virtualDisplay: true,
                                                          directWireless: false, sendAudio: true),
                                  persistent: true, virtualDisplayAvailable: true, softwareEncoder: false)
    state.microphone = MicrophoneState(state: MicrophoneState.inUse)
    let noMicGrant = ScopedSettings.state(state, virtualDisplay: true, microphoneGranted: false)
    check(!noMicGrant.virtualDisplayAvailable && noMicGrant.virtualDisplayNote == nil,
          "scoped settings: the virtual display switch is not offered")
    check(noMicGrant.settings.virtualDisplay, "scoped settings: the Mac's running switch is still shown")
    check(noMicGrant.microphone == nil, "scoped settings: no microphone without the grant")
    let withMicGrant = ScopedSettings.state(state, virtualDisplay: false, microphoneGranted: true)
    check(withMicGrant.settings.virtualDisplay == false && withMicGrant.microphone?.state == MicrophoneState.inUse,
          "scoped settings: the grant's microphone, and the running switch off when it is")
    check(withMicGrant.settings.maxFPS == 120 && withMicGrant.settings.bitrate == 15_000_000,
          "scoped settings: the quality is the ordinary state, unchanged")
}

// A scoped share's quality, the pure parts (LiveQuality's helpers): a target's scale compared as
// the capture runs it, a pick of the same picture, a change that moved no quality knob, and the
// encoder target at the rate that runs rather than the one requested.
do {
    eq(LiveQuality.effectiveScale(2, displayScale: 1), 1, "scoped quality: 2 is 1 on a 1x display")
    eq(LiveQuality.effectiveScale(2, displayScale: nil), 2, "scoped quality: no display scale, the knob")
    check(LiveQuality.samePicture(appliedFPS: 60, appliedScale: 2, pickedFPS: 60, pickedScale: 1, displayScale: 1),
          "scoped quality: 2 and 1 are one picture on a 1x display, so a bitrate is live")
    check(!LiveQuality.samePicture(appliedFPS: 60, appliedScale: 2, pickedFPS: 60, pickedScale: 1, displayScale: 2),
          "scoped quality: … and two on a Retina one")
    check(!LiveQuality.samePicture(appliedFPS: 60, appliedScale: 2, pickedFPS: 30, pickedScale: 2, displayScale: 2),
          "scoped quality: another rate is another picture")
    var quiet = standard
    quiet.sendAudio = !standard.sendAudio
    check(!LiveQuality.qualityMoved(from: standard, to: quiet), "scoped quality: a Send Audio toggle moves no quality")
    var crisp = standard
    crisp.prioritizeSpeed = !standard.prioritizeSpeed
    check(!LiveQuality.qualityMoved(from: standard, to: crisp), "scoped quality: the encoder's speed is its own path")
    var faster = standard
    faster.maxFPS = 60
    check(LiveQuality.qualityMoved(from: standard, to: faster), "scoped quality: a rate does")
    faster = standard; faster.awayBitrate = 8_000_000
    check(LiveQuality.qualityMoved(from: standard, to: faster), "scoped quality: a pair does, away too")
    eq(QualityLimits.encoderTarget(bitrate: 40_000_000, fps: 48), 32_000_000,
       "scoped quality: the target at the running rate, not the requested one")
}

print(failures == 0 ? "away-quality: all passed" : "away-quality: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
