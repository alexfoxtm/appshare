import Foundation

// ScreenRatePolicy (iOSClient/ScreenRatePolicy.swift) and the way StreamClient, StreamScreen,
// HostSettingsPanel, AudioOutput and MacMenuHub use it (issue #209): a session asks the Mac for the
// rate of its own window's screen, not whichever foreground-active scene comes first in Stage Manager,
// and follows that screen when the window moves between screens. The UI files are read as source text.
var checks = 0, failures = 0
func check(_ what: String, _ ok: Bool) {
    checks += 1
    if ok { print("ok   \(what)") } else { failures += 1; print("FAIL \(what)") }
}

// MARK: - The rule: own screen wins, then connected-scene fallbacks

let iPad = 120, external = 60
check("an iPad window on its 120 Hz screen ignores a foreground-active 60 Hz external scene",
      ScreenRatePolicy.maximum(owning: iPad, foregroundActive: external, firstConnected: external) == 120)
check("an external-display window on its 60 Hz screen ignores a foreground-active 120 Hz iPad scene",
      ScreenRatePolicy.maximum(owning: external, foregroundActive: iPad, firstConnected: iPad) == 60)
check("the same external window after moving from the iPad screen is 60",
      ScreenRatePolicy.maximum(owning: external, foregroundActive: external, firstConnected: external) == 60)
check("the same iPad window after moving back is 120",
      ScreenRatePolicy.maximum(owning: iPad, foregroundActive: iPad, firstConnected: iPad) == 120)
check("a 60 Hz own screen wins even when another connected scene is first",
      ScreenRatePolicy.maximum(owning: external, foregroundActive: nil, firstConnected: iPad) == 60)

// With a single window, nothing changes: before a window attaches, the old connected-scene rule.
check("no owning scene yet: the foreground-active connected scene is used",
      ScreenRatePolicy.maximum(owning: nil, foregroundActive: iPad, firstConnected: external) == 120)
check("no owning scene yet: a 60 Hz foreground-active scene stays 60",
      ScreenRatePolicy.maximum(owning: nil, foregroundActive: external, firstConnected: iPad) == 60)
check("no owning scene and no active scene: the first connected scene is used",
      ScreenRatePolicy.maximum(owning: nil, foregroundActive: nil, firstConnected: external) == 60)
check("no screen at all: 60", ScreenRatePolicy.maximum(owning: nil, foregroundActive: nil, firstConnected: nil) == 60)
check("the ceiling is held to 30", ScreenRatePolicy.maximum(owning: 1, foregroundActive: 120, firstConnected: 120) == 30)
check("29 is held to 30", ScreenRatePolicy.maximum(owning: 29, foregroundActive: nil, firstConnected: nil) == 30)
check("30 stays 30", ScreenRatePolicy.maximum(owning: 30, foregroundActive: nil, firstConnected: nil) == 30)
check("60 stays 60", ScreenRatePolicy.maximum(owning: 60, foregroundActive: 120, firstConnected: 120) == 60)

// MARK: - Wanted rate: Low Power Mode and away-from-home caps unchanged

check("ProMotion at home asks for 120", ScreenRatePolicy.wanted(ceiling: 120, lowPowerMode: false, remote: false) == 120)
check("a 60 Hz screen at home asks for 60", ScreenRatePolicy.wanted(ceiling: 60, lowPowerMode: false, remote: false) == 60)
check("Low Power Mode caps 120 at 60", ScreenRatePolicy.wanted(ceiling: 120, lowPowerMode: true, remote: false) == 60)
check("Low Power Mode leaves 60 at 60", ScreenRatePolicy.wanted(ceiling: 60, lowPowerMode: true, remote: false) == 60)
check("away from home caps 120 at 60", ScreenRatePolicy.wanted(ceiling: 120, lowPowerMode: false, remote: true) == 60)
check("away from home leaves 60 at 60", ScreenRatePolicy.wanted(ceiling: 60, lowPowerMode: false, remote: true) == 60)
check("Low Power Mode and away both stay 60", ScreenRatePolicy.wanted(ceiling: 120, lowPowerMode: true, remote: true) == 60)
check("a 30 Hz cap stays 30 at home, away, and in Low Power Mode",
      ScreenRatePolicy.wanted(ceiling: 30, lowPowerMode: false, remote: false) == 30
        && ScreenRatePolicy.wanted(ceiling: 30, lowPowerMode: true, remote: false) == 30
        && ScreenRatePolicy.wanted(ceiling: 30, lowPowerMode: false, remote: true) == 30)

// MARK: - Wiring in the app sources

func source(_ path: String) -> String {
    (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}
let viewport = source("iOSClient/StreamClient+Viewport.swift")
let client = source("iOSClient/StreamClient.swift")
let screen = source("iOSClient/StreamScreen.swift")
let settings = source("iOSClient/HostSettingsPanel.swift")
let hub = source("iOSClient/MacMenuHub.swift")
let audio = source("iOSClient/AudioOutput.swift")
let project = source("iOSClient/Sill.xcodeproj/project.pbxproj")
check("the app sources are readable",
      !viewport.isEmpty && !client.isEmpty && !screen.isEmpty && !settings.isEmpty && !hub.isEmpty && !audio.isEmpty
        && !project.isEmpty)
check("the iPad app target compiles ScreenRatePolicy.swift",
      project.contains("ScreenRatePolicy.swift in Sources */ = {isa = PBXBuildFile")
        && project.contains("A1000001000000000000A209 /* ScreenRatePolicy.swift in Sources */,"))

check("screenMaximumFPS is per client and reads this session's own window scene",
      viewport.contains("owning: owningViewerScene?.screen.maximumFramesPerSecond")
        && !viewport.contains("static func screenMaximumFPS"))
check("wantedFPS is per client and uses ScreenRatePolicy",
      viewport.contains("func wantedFPS(remote: Bool = false) -> Int")
        && viewport.contains("ScreenRatePolicy.wanted(ceiling: screenMaximumFPS,")
        && !viewport.contains("static func wantedFPS"))
check("the connected-scene fallbacks remain for a client without its window yet",
      viewport.contains("active?.screen.maximumFramesPerSecond")
        && viewport.contains("scenes.first?.screen.maximumFramesPerSecond")
        && viewport.contains("ScreenRatePolicy.maximum(owning: owning,"))
check("screenMaximumFPS is published, refreshed from the window and feeds the sound's refresh",
      client.contains("@Published var screenMaximumFPS: Int = StreamClient.initialScreenMaximumFPS()")
        && viewport.contains("func refreshScreenMaximumFPS()")
        && viewport.contains("sound.setRefresh(1 / Double(next))")
        && audio.contains("func setRefresh(_ refresh: Double)"))
check("screen changes are observed, with a one-second check for a scene moved between screens",
      viewport.contains("func observeScreenRate()")
        && viewport.contains("UIScreen.modeDidChangeNotification")
        && viewport.contains("Timer(timeInterval: 1, repeats: true)")
        && client.contains("observeScreenRate()")
        && client.contains("screenRateTimer?.invalidate()"))
check("the session window's observer follows its scene's screen",
      hub.contains("scene?.observe(\\.screen, options: [.new])")
        && hub.contains("override func layoutSubviews()")
        && hub.contains("client.refreshScreenMaximumFPS()"))
check("the home move sends this session's screen rate",
      client.contains("home.fps = wantedFPS(remote: false)")
        && !client.contains("StreamClient.wantedFPS"))
check("sendViewport re-reads and sends this session's screen rate",
      screen.contains("client.refreshScreenMaximumFPS()")
        && screen.contains("let fps = client.wantedFPS(remote: client.awayCapsFrameRate)")
        && screen.contains(".onChange(of: client.screenMaximumFPS) { _, _ in sendViewport(after: 0.25) }")
        && !screen.contains("StreamClient.wantedFPS")
        && !screen.contains("StreamClient.screenMaximumFPS"))
check("the Settings footnote names this window's screen's rate",
      settings.contains("let wanted = client.wantedFPS(remote: away)")
        && settings.contains("if away, client.wantedFPS() > wanted")
        && settings.contains("client.screenMaximumFPS >= 120")
        && !settings.contains("StreamClient.wantedFPS")
        && !settings.contains("StreamClient.screenMaximumFPS"))

print(failures == 0 ? "screen-fps: \(checks) checks passed" : "FAIL: \(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
