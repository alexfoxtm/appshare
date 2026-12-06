import CoreGraphics
import Foundation
import ImageIO

var fails = 0
var passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}

func near(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01
        && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
}

func solid(_ width: Int, _ height: Int, _ red: UInt8, _ green: UInt8, _ blue: UInt8) -> CGImage {
    MirrorSpacePreviews.solid(size: CGSize(width: width, height: height), red: red, green: green, blue: blue)!
}

func sample(_ image: CGImage, _ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
    var pixel = [UInt8](repeating: 0, count: 4)
    return pixel.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(y), width: CGFloat(image.width), height: CGFloat(image.height)))
        return (buffer[0], buffer[1], buffer[2])
    }
}

func same(_ got: (UInt8, UInt8, UInt8), _ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
    got.0 == red && got.1 == green && got.2 == blue
}

let display = CGRect(x: 0, y: 0, width: 100, height: 50)
let card = CGSize(width: 40, height: 20)
let back = MirrorSpacePreviews.Window(frame: CGRect(x: 0, y: 0, width: 60, height: 50), minimized: false, order: 2)
let front = MirrorSpacePreviews.Window(frame: CGRect(x: 40, y: 0, width: 20, height: 50), minimized: false, order: 0)
let placed = MirrorSpacePreviews.layout(windows: [back, front], display: display, card: card)
check("two windows: back is drawn first and both are scaled into the card",
      placed.count == 2 && placed[0].index == 0 && placed[1].index == 1
        && near(placed[0].destination, CGRect(x: 0, y: 0, width: 24, height: 20))
        && near(placed[1].destination, CGRect(x: 16, y: 0, width: 8, height: 20)))

let minimized = MirrorSpacePreviews.Window(frame: CGRect(x: 0, y: 0, width: 100, height: 50), minimized: true, order: 0)
check("a minimized window is not placed",
      MirrorSpacePreviews.layout(windows: [minimized, front], display: display, card: card).map(\.index) == [1])

let outside = MirrorSpacePreviews.Window(frame: CGRect(x: 200, y: 0, width: 10, height: 10), minimized: false, order: 0)
let empty = MirrorSpacePreviews.Window(frame: CGRect(x: 0, y: 0, width: 0, height: 10), minimized: false, order: 1)
check("a window outside the display, or with no area, is not placed",
      MirrorSpacePreviews.layout(windows: [outside, empty], display: display, card: card).isEmpty)

var many: [MirrorSpacePreviews.Window] = []
for order in 0..<13 {
    many.append(.init(frame: CGRect(x: order * 10, y: 0, width: 10, height: 10), minimized: false, order: order))
}
let capped = MirrorSpacePreviews.layout(windows: many, display: CGRect(x: 0, y: 0, width: 130, height: 10),
                                        card: CGSize(width: 130, height: 10))
check("the thirteenth, furthest window is dropped and the front twelve stay",
      capped.count == 12 && !capped.contains(where: { $0.order == 12 }) && capped.contains(where: { $0.order == 0 }))

let huge = MirrorSpacePreviews.Window(frame: CGRect(x: -50, y: -10, width: 300, height: 200), minimized: false, order: 0)
let tiny = MirrorSpacePreviews.Window(frame: CGRect(x: 10, y: 10, width: 2, height: 2), minimized: false, order: 1)
let sized = MirrorSpacePreviews.layout(windows: [huge, tiny], display: display, card: CGSize(width: 200, height: 100))
check("one very large window is clipped to the display and one very small window stays in proportion",
      sized.count == 2
        && near(sized.first(where: { $0.index == 0 })!.destination, CGRect(x: 0, y: 0, width: 200, height: 100))
        && near(sized.first(where: { $0.index == 1 })!.destination, CGRect(x: 20, y: 76, width: 4, height: 4)))

let full = MirrorSpacePreviews.Window(frame: display, minimized: false, order: 0)
let filled = MirrorSpacePreviews.layout(windows: [full], display: display, card: CGSize(width: 40, height: 40))
check("a full-screen window fills the fitted display and leaves the letterbox",
      filled.count == 1 && near(filled[0].destination, CGRect(x: 0, y: 10, width: 40, height: 20)))

let blue = solid(8, 8, 0, 0, 255)
let red = solid(8, 8, 255, 0, 0)
let composed = MirrorSpacePreviews.compose(images: [blue, red], windows: [back, front], display: display, card: card)!
check("composed pixels: the back window, the front window over the overlap, and the plain fill",
      same(sample(composed, 4, 10), 0, 0, 255)
        && same(sample(composed, 20, 10), 255, 0, 0)
        && same(sample(composed, 36, 10), 44, 44, 46))

let wide = paintSplit()
let wideWindow = MirrorSpacePreviews.Window(frame: CGRect(x: 0, y: 0, width: 30, height: 10), minimized: false, order: 0)
let clipped = MirrorSpacePreviews.compose(images: [wide], windows: [wideWindow],
                                          display: CGRect(x: 0, y: 0, width: 10, height: 10),
                                          card: CGSize(width: 10, height: 10))!
check("a window wider than the display keeps its left-hand pixels instead of squeezing",
      same(sample(clipped, 2, 5), 255, 0, 0) && same(sample(clipped, 8, 5), 255, 0, 0))

let letter = MirrorSpacePreviews.compose(images: [red], windows: [full], display: display, card: CGSize(width: 40, height: 40))!
check("letterbox bars stay the plain fill and the window sits between them",
      same(sample(letter, 20, 2), 44, 44, 46) && same(sample(letter, 20, 20), 255, 0, 0)
        && same(sample(letter, 20, 37), 44, 44, 46))

let emptyCard = MirrorSpacePreviews.compose(images: [], windows: [], display: display, card: card)!
check("an empty Space is a plain background", same(sample(emptyCard, 3, 3), 44, 44, 46))

let green = solid(4, 4, 0, 180, 0)
let backed = MirrorSpacePreviews.compose(images: [red], windows: [front], display: display, card: card, background: green)!
check("a background shows where no window covers it",
      same(sample(backed, 4, 10), 0, 180, 0) && same(sample(backed, 20, 10), 255, 0, 0))

let jpeg = MirrorSpacePreviews.jpegData(emptyCard, maxBytes: 65_536)!
check("a card JPEG fits the session thumbnail budget and starts with the JPEG marker",
      jpeg.count <= 65_536 - 44 && jpeg.starts(with: [0xff, 0xd8]))
check("a JPEG that cannot fit the cap is refused",
      MirrorSpacePreviews.jpegData(emptyCard, maxBytes: 20) == nil)

func open(flagged: Bool = true, holdsGrant: Bool = true, locked: Bool = false, switching: Bool = false,
          seconds: TimeInterval? = nil, bytes: Bool = true) -> MirrorSpacePreviews.Decision {
    .init(flagged: flagged, holdsGrant: holdsGrant, locked: locked, switching: switching,
          secondsSinceRefresh: seconds, bytesChanged: bytes)
}
check("send when the viewer asked, holds the grant, and this Space has never been sent",
      MirrorSpacePreviews.shouldSend(open()))
check("an old viewer without the flag is not sent a picture", !MirrorSpacePreviews.shouldSend(open(flagged: false)))
check("a viewer that does not hold the Mirror grant is not sent a picture",
      !MirrorSpacePreviews.shouldSend(open(holdsGrant: false)))
check("a locked Mac is not sent a picture", !MirrorSpacePreviews.shouldSend(open(locked: true)))
check("a Space switch in progress is not sent a picture", !MirrorSpacePreviews.shouldSend(open(switching: true)))
check("nine seconds since the last refresh is too soon", !MirrorSpacePreviews.shouldSend(open(seconds: 9.9)))
check("ten seconds since the last refresh may send", MirrorSpacePreviews.shouldSend(open(seconds: 10)))
check("unchanged bytes are not sent", !MirrorSpacePreviews.shouldSend(open(seconds: 10, bytes: false)))
check("a non-finite interval does not send",
      !MirrorSpacePreviews.shouldSend(open(seconds: .nan)) && !MirrorSpacePreviews.shouldSend(open(seconds: .infinity))
        && !MirrorSpacePreviews.shouldSend(open(seconds: -1)))

let ready = open()
var store = MirrorSpacePreviews.Store()
let desks = [
    MirrorSpacePreviews.Desk(display: "display-a", space: "1", streamed: true),
    MirrorSpacePreviews.Desk(display: "display-a", space: "2", streamed: false),
    MirrorSpacePreviews.Desk(display: "display-b", space: "3", streamed: false),
    MirrorSpacePreviews.Desk(display: "display-b", space: "4", streamed: false),
]
check("two displays: every Space except the one being streamed is due",
      MirrorSpacePreviews.due(desks: desks, store: store, now: 100, decision: ready)
        == ["display-a:2", "display-b:3", "display-b:4"])

store.store("display-a:2", bytes: Data([1]), at: 100)
store.store("display-a:9", bytes: Data([9]), at: 100)
store.retain(["display-a:1", "display-a:2", "display-b:3", "display-b:4"])
check("a Space removed while its picture is stored drops that picture and keeps the rest",
      store.picture("display-a:9") == nil && store.picture("display-a:2") == Data([1]))
check("a Space added to the catalog is due, and one refreshed just now is not",
      MirrorSpacePreviews.due(desks: desks + [.init(display: "display-a", space: "5", streamed: false)],
                             store: store, now: 105, decision: ready)
        == ["display-b:3", "display-b:4", "display-a:5"])

let moved = [
    MirrorSpacePreviews.Desk(display: "display-a", space: "1", streamed: false),
    MirrorSpacePreviews.Desk(display: "display-a", space: "2", streamed: false),
    MirrorSpacePreviews.Desk(display: "display-b", space: "3", streamed: true),
    MirrorSpacePreviews.Desk(display: "display-b", space: "4", streamed: false),
]
check("when the streamed display changes, its old Space becomes due and its new current Space does not",
      MirrorSpacePreviews.due(desks: moved, store: store, now: 200, decision: ready)
        == ["display-a:1", "display-a:2", "display-b:4"])

store.reset()
check("reset for a reconnect, a stopped Mirror, or a lock drops every stored picture",
      store.picture("display-a:2") == nil
        && MirrorSpacePreviews.due(desks: desks, store: store, now: 300, decision: ready)
            == ["display-a:2", "display-b:3", "display-b:4"])
check("after a reset the same bytes are treated as changed", store.changed("display-a:2", bytes: Data([1])))

check("pictures are composed only for the granted display",
      MirrorSpacePreviews.desksToPicture(desks, grantDisplay: "display-a").map(\.space) == ["1", "2"])
check("another display's Spaces are not composed",
      MirrorSpacePreviews.desksToPicture(desks, grantDisplay: "DISPLAY-B").map(\.space) == ["3", "4"])
check("no grant composes nothing",
      MirrorSpacePreviews.desksToPicture(desks, grantDisplay: nil).isEmpty
        && MirrorSpacePreviews.desksToPicture(desks, grantDisplay: "").isEmpty)
let (gate, gateRecipient, gateGeneration) = mirrorGate()
func gateAllows(picture: String?, grant: String?) -> Bool {
    gate.allows(.mirrorWorkspacePreview, to: gateRecipient, generation: gateGeneration,
                previewDisplay: picture, grantDisplay: grant)
}
check("the send gate accepts the granted display", gateAllows(picture: "Display-A", grant: "display-a"))
check("the send gate refuses another display", !gateAllows(picture: "display-b", grant: "display-a"))
check("the send gate refuses a picture with no grant display",
      !gateAllows(picture: "display-a", grant: nil)
        && !gateAllows(picture: "", grant: "display-a")
        && !gateAllows(picture: "display-a", grant: ""))

var returned = MirrorSpacePreviews.Store()
returned.store("display-a:2", bytes: Data([1, 2, 3]), at: 100)
returned.forgetSent()
let sinceReturn = returned.secondsSince("display-a:2", now: 105)
check("the viewer returning forgets the sent bytes and keeps the refresh time",
      returned.picture("display-a:2") == nil && sinceReturn == 5
        && returned.changed("display-a:2", bytes: Data([1, 2, 3])))
check("a poll before the interval does not send the forgotten picture",
      !MirrorSpacePreviews.shouldSend(open(seconds: sinceReturn, bytes: true)))
check("one refresh after the return sends it once",
      MirrorSpacePreviews.shouldSend(open(seconds: returned.secondsSince("display-a:2", now: 110), bytes: true)))
returned.store("display-a:2", bytes: Data([1, 2, 3]), at: 110)
check("the same bytes are not sent again on the next poll",
      !returned.changed("display-a:2", bytes: Data([1, 2, 3]))
        && !MirrorSpacePreviews.shouldSend(open(seconds: 0, bytes: false)))

let otherApp = MirrorSpacePreviews.WindowMark(pid: 20, windowID: 200)
let minimizedHere = MirrorSpacePreviews.WindowMark(pid: 10, windowID: 100)
check("a minimized window of another app at the same frame does not hide a visible window",
      !MirrorSpacePreviews.hides(pid: 10, windowID: 100, marks: [otherApp]))
check("the minimized window itself is skipped",
      MirrorSpacePreviews.hides(pid: minimizedHere.pid, windowID: minimizedHere.windowID, marks: [minimizedHere]))
check("a zero window id is not an identity and does not hide a window",
      !MirrorSpacePreviews.hides(pid: 10, windowID: 0, marks: [.init(pid: 10, windowID: 0)])
        && !MirrorSpacePreviews.hides(pid: 0, windowID: 100, marks: [.init(pid: 0, windowID: 100)]))

var seventeen: [MirrorSpacePreviews.Desk] = []
for number in 1...17 {
    seventeen.append(.init(display: String(format: "display-%02d", number), space: "1", streamed: false))
}
let grantedOfSeventeen = MirrorSpacePreviews.desksToPicture(seventeen, grantDisplay: "display-03")
check("17 displays with a valid catalog still give the granted display's pictures",
      MirrorSpacePreviews.composes(activeDisplays: 17)
        && grantedOfSeventeen.map(\.display) == ["display-03"]
        && MirrorSpacePreviews.due(desks: grantedOfSeventeen, store: MirrorSpacePreviews.Store(), now: 0, decision: ready)
            == ["display-03:1"])
check("no active display composes nothing, 64 still do, and 65 do not",
      !MirrorSpacePreviews.composes(activeDisplays: 0)
        && MirrorSpacePreviews.composes(activeDisplays: 64)
        && !MirrorSpacePreviews.composes(activeDisplays: 65))

var slot = MirrorSpacePreviews.Pass()
let flying = slot.start()
check("a capture pass takes the only slot", flying != nil && slot.inFlight)
slot.cancel()
let overlapped = slot.start()
check("reset keeps the slot until the cancelled pass returns",
      overlapped == nil && slot.inFlight && flying.map { !slot.current($0) } == true)
slot.finish()
let resumed = slot.start()
check("the slot frees once that pass returns, and the next grant starts one pass",
      resumed != nil && resumed.map { slot.current($0) } == true)
slot.finish()

let stampA = MirrorSpacePreviews.refreshStamp(produced: 0, passStarted: 0)
let stampB = MirrorSpacePreviews.refreshStamp(produced: 9, passStarted: 0)
var clocks = MirrorSpacePreviews.Store()
clocks.store("d:1", bytes: Data([1]), at: stampA)
clocks.store("d:2", bytes: Data([1]), at: stampB)
check("the interval is measured from each Space's own time",
      MirrorSpacePreviews.due(desks: [.init(display: "d", space: "1", streamed: false),
                                      .init(display: "d", space: "2", streamed: false)],
                             store: clocks, now: 10, decision: ready) == ["d:1"])

let topWindow = MirrorSpacePreviews.Window(frame: CGRect(x: 0, y: 0, width: 100, height: 20), minimized: false, order: 0)
let topCard = MirrorSpacePreviews.compose(images: [red], windows: [topWindow],
                                          display: CGRect(x: 0, y: 0, width: 100, height: 100),
                                          card: CGSize(width: 40, height: 40))!
check("a window at the top of the display lands in the top of the card",
      same(sample(topCard, 20, 36), 255, 0, 0) && same(sample(topCard, 20, 4), 44, 44, 46))

var reconnected = MirrorSpacePreviews.Store()
reconnected.store("display-a:2", bytes: Data([1]), at: 1)
reconnected.reset()
check("a reconnect drops the stored picture, so the same bytes are due again",
      reconnected.picture("display-a:2") == nil && reconnected.changed("display-a:2", bytes: Data([1])))
let movedToB = MirrorSpacePreviews.desksToPicture(desks, grantDisplay: "display-b")
var held = MirrorSpacePreviews.Store()
held.store("display-a:2", bytes: Data([1]), at: 15)
held.store("display-b:3", bytes: Data([3]), at: 15)
held.retain(Set(movedToB.map { MirrorSpacePreviews.Store.key(display: $0.display, space: $0.space) }))
check("the grant moves from A to B: A's pictures drop and B's Spaces are composed",
      held.picture("display-a:2") == nil && held.picture("display-b:3") == Data([3])
        && movedToB.map(\.space) == ["3", "4"]
        && MirrorSpacePreviews.due(desks: movedToB, store: held, now: 20, decision: ready) == ["display-b:4"])
check("Mirror stopping while a capture is awaiting still holds the one slot",
      overlapped == nil)
check("a locked Mac is still not sent a picture, and an old viewer without the flag is still not sent one",
      !MirrorSpacePreviews.shouldSend(open(locked: true)) && !MirrorSpacePreviews.shouldSend(open(flagged: false)))

var hungPass = MirrorSpacePreviews.Pass()
let hungToken = hungPass.start()!
check("a screenshot that never returns ends the pass within one timeout",
      MirrorSpacePreviews.ShotBudget.timeout == 2
        && hungPass.current(hungToken)
        && MirrorSpacePreviews.ShotBudget.decide(returned: false, passCurrent: true, hasImage: false) == .endPass)
hungPass.cancel()
check("Mirror stopping while that screenshot hangs still holds the one slot",
      hungPass.inFlight && hungPass.start() == nil)
let late = MirrorSpacePreviews.ShotBudget.decide(returned: true, passCurrent: hungPass.current(hungToken), hasImage: true)
hungPass.finish()
let restarted = hungPass.start()
check("the slot is free after the hung pass ends, and a late result is discarded",
      late == .discard && restarted.map { hungPass.current($0) } == true)
if restarted != nil { hungPass.finish() }

let launchA = Date(timeIntervalSince1970: 1_000)
let launchOld = Date(timeIntervalSince1970: 1_100)
let launchNew = Date(timeIntervalSince1970: 1_200)
let launchLater = Date(timeIntervalSince1970: 1_300)
let runningApps: [pid_t: Date] = [100: launchA, 150: launchNew, 200: launchLater]
let fixedAllowed: [pid_t: Date] = [100: launchA, 150: launchOld, 160: launchA, 999: launchA]
check("normal Mirror admits other apps and ownerless windows, and refuses own pid",
      MirrorSpacePreviews.admitsWindow(pid: 200, ownPID: 999, includedApplications: nil, runningLaunchDate: { runningApps[$0] })
        && MirrorSpacePreviews.admitsWindow(pid: nil, ownPID: 999, includedApplications: nil, runningLaunchDate: { runningApps[$0] })
        && !MirrorSpacePreviews.admitsWindow(pid: 999, ownPID: 999, includedApplications: nil, runningLaunchDate: { runningApps[$0] }))
check("fixed-list Mirror admits only a still-running app with matching launch date",
      MirrorSpacePreviews.admitsWindow(pid: 100, ownPID: 999, includedApplications: fixedAllowed, runningLaunchDate: { runningApps[$0] })
        && !MirrorSpacePreviews.admitsWindow(pid: 200, ownPID: 999, includedApplications: fixedAllowed, runningLaunchDate: { runningApps[$0] })
        && !MirrorSpacePreviews.admitsWindow(pid: 150, ownPID: 999, includedApplications: fixedAllowed, runningLaunchDate: { runningApps[$0] })
        && !MirrorSpacePreviews.admitsWindow(pid: 160, ownPID: 999, includedApplications: fixedAllowed, runningLaunchDate: { runningApps[$0] })
        && !MirrorSpacePreviews.admitsWindow(pid: nil, ownPID: 999, includedApplications: fixedAllowed, runningLaunchDate: { runningApps[$0] })
        && !MirrorSpacePreviews.admitsWindow(pid: 999, ownPID: 999, includedApplications: fixedAllowed, runningLaunchDate: { runningApps[$0] }))

var orderStore = MirrorSpacePreviews.Store()
let catalogKeys = ["d:2", "d:3", "d:4", "d:5"]
check("orderDue starts in catalog order when no Space has been attempted",
      MirrorSpacePreviews.orderDue(catalogKeys, store: orderStore) == ["d:2", "d:3", "d:4", "d:5"])
orderStore.touch("d:3", at: 100)
orderStore.touch("d:2", at: 100)
check("orderDue puts never-attempted Spaces first, then least recently attempted even on equal timestamps",
      MirrorSpacePreviews.orderDue(catalogKeys, store: orderStore) == ["d:4", "d:5", "d:3", "d:2"])
orderStore.store("d:4", bytes: Data([4]), at: 102)
orderStore.forgetSent()
check("forgetSent keeps attempt order",
      MirrorSpacePreviews.orderDue(catalogKeys, store: orderStore) == ["d:5", "d:3", "d:2", "d:4"])
orderStore.retain(["d:2", "d:4", "d:5"])
let afterRetain = MirrorSpacePreviews.orderDue(["d:2", "d:3", "d:4", "d:5"], store: orderStore)
orderStore.reset()
let afterReset = MirrorSpacePreviews.orderDue(catalogKeys, store: orderStore)
check("retain drops a removed Space's attempt record and reset restores catalog order",
      afterRetain == ["d:3", "d:5", "d:2", "d:4"] && afterReset == ["d:2", "d:3", "d:4", "d:5"])

await runEngineChecks()

final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return false }
        done = true
        return true
    }
}

final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

func boundedSyntheticShot(timeout: TimeInterval,
                          onTimeout: (@Sendable () -> Void)? = nil,
                          invoke: @escaping @Sendable (@escaping @Sendable ((UInt8, UInt8, UInt8)?) -> Void) -> Void) async -> MirrorSpacePreviewEngine.Fetch {
    let once = OnceGate()
    let deadline = DispatchTime.now() + timeout
    let outcome: (timedOut: Bool, color: (UInt8, UInt8, UInt8)?) = await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: deadline) {
            if once.first() {
                onTimeout?()
                continuation.resume(returning: (true, nil))
            }
        }
        DispatchQueue.global(qos: .utility).async {
            guard DispatchTime.now() < deadline else {
                if once.first() {
                    onTimeout?()
                    continuation.resume(returning: (true, nil))
                }
                return
            }
            invoke { color in
                guard once.first() else { return }
                continuation.resume(returning: (false, color))
            }
        }
    }
    if outcome.timedOut { return .hung }
    guard let color = outcome.color,
          let image = MirrorSpacePreviews.solid(size: CGSize(width: 20, height: 20),
                                                red: color.0, green: color.1, blue: color.2) else { return .empty }
    return .ready(image)
}

func fairBeforeRepeat(_ requests: [CGWindowID], allDue: Set<CGWindowID>) -> Bool {
    for index in requests.indices {
        let id = requests[index]
        if let next = requests[(index + 1)...].firstIndex(of: id) {
            let between = Set(requests[(index + 1)..<next])
            if !allDue.subtracting([id]).isSubset(of: between) { return false }
        }
    }
    return true
}

func decodeJPEG(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

func closeColor(_ got: (UInt8, UInt8, UInt8), _ red: UInt8, _ green: UInt8, _ blue: UInt8, tolerance: Int = 18) -> Bool {
    abs(Int(got.0) - Int(red)) <= tolerance
        && abs(Int(got.1) - Int(green)) <= tolerance
        && abs(Int(got.2) - Int(blue)) <= tolerance
}

@MainActor
func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 4) async -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

@MainActor
func runEngineChecks() async {
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
    let fullFrame = CGRect(x: 10, y: 10, width: 80, height: 80)

    // 1. Reviewer's timing case through the production engine (real 2 s ShotBudget.timeout):
    // Space 1 is current, Space 2 responds after 2.25 s, Space 3 after 10 ms.
    do {
        let starts = LockedBox<[CGWindowID]>([])
        let returns = LockedBox<[CGWindowID]>([])
        let slowSpace2 = LockedBox<Bool>(true)
        var clockOffset: TimeInterval = 0
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime + clockOffset }

        func makeWindow(id: CGWindowID, color: (UInt8, UInt8, UInt8)) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                await boundedSyntheticShot(timeout: MirrorSpacePreviews.ShotBudget.timeout) { done in
                    starts.withLock { $0.append(id) }
                    let delay: TimeInterval = (id == 2 && slowSpace2.withLock { $0 }) ? 2.25 : 0.01
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                        returns.withLock { $0.append(id) }
                        done(color)
                    }
                }
            }
        }

        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { [makeWindow(id: 2, color: (0, 80, 220)), makeWindow(id: 3, color: (0, 200, 60))] },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: now
        ))
        let recipient = NSObject()
        let displayID = UUID().uuidString.lowercased()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: displayID, bounds: bounds, current: "1",
                                                 ids: ["1", "2", "3"], streamed: true)
        var sent: [MirrorWorkspacePreview] = []
        func poll() {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: now(), desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded) } })
        }

        // Pass 1: Space 2 misses the 2 s deadline; its late callback at 2.25 s must not send anything.
        poll()
        let pass1Ended = await waitUntil({ !engine.passInFlight }, timeout: 3.0)
        let timedOutAt = now()
        let lateArrived = await waitUntil({ returns.withLock { $0.contains(2) } }, timeout: 1.0)
        try? await Task.sleep(nanoseconds: 30_000_000)
        check("reviewer timing pass 1: Space 2 times out, late callback is discarded, and pass slot frees",
              pass1Ended && lateArrived && !engine.passInFlight
                && starts.withLock { $0 } == [2] && returns.withLock { $0 } == [2] && sent.isEmpty)

        // Pass 2 (one pass after Space 2 times out): Space 3's card is sent.
        poll()
        let pass2Ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let card3Pixel = sent.first.flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        check("reviewer timing pass 2: Space 3's card is sent within one pass after Space 2 times out",
              pass2Ended && starts.withLock { $0 } == [2, 3] && sent.map(\.space) == [3]
                && card3Pixel.map { closeColor($0, 0, 200, 60) } == true)

        // Before Space 2's 10 s interval: Space 2 is not retried.
        clockOffset += max(0, (timedOutAt + 9.4) - now())
        poll()
        try? await Task.sleep(nanoseconds: 40_000_000)
        check("Space 2 is not tried again before its 10 s interval",
              !engine.passInFlight && starts.withLock { $0 } == [2, 3] && sent.map(\.space) == [3])

        // After Space 2's 10 s interval, and the slow window becomes fast again: Space 2 is tried and sent.
        slowSpace2.withLock { $0 = false }
        clockOffset += max(0, (timedOutAt + 10.15) - now())
        poll()
        let pass3Ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let card2Pixel = sent.last.flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        check("Space 2 is tried again after its own interval and sends once the slow window becomes fast again",
              pass3Ended && starts.withLock { $0 } == [2, 3, 2] && sent.map(\.space) == [3, 2]
                && card2Pixel.map { closeColor($0, 0, 80, 220) } == true)
    }

    // 2. A capture that never returns holds the single slot while pending, then frees it and lets Space 3 send.
    do {
        let starts = LockedBox<[CGWindowID]>([])
        var clock: TimeInterval = 100
        let shotTimeout: TimeInterval = 0.15
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: {
                [
                    MirrorSpacePreviewEngine.SourceWindow(id: 2, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                        await boundedSyntheticShot(timeout: shotTimeout) { _ in
                            starts.withLock { $0.append(2) }
                            // Callback never invoked.
                        }
                    },
                    MirrorSpacePreviewEngine.SourceWindow(id: 3, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                        await boundedSyntheticShot(timeout: shotTimeout) { done in
                            starts.withLock { $0.append(3) }
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { done((0, 200, 60)) }
                        }
                    },
                ]
            },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clock }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: ["1", "2", "3"], streamed: true)
        var sent: [UInt64] = []
        func poll() {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clock, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
        }

        poll()
        let started = await waitUntil({ starts.withLock { $0 } == [2] }, timeout: 1.0)
        let busyWhileHanging = engine.passInFlight
        // Overlapping poll must not start a second pass.
        poll()
        try? await Task.sleep(nanoseconds: 20_000_000)
        let stillSingle = starts.withLock { $0 } == [2]
        let freed = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        clock += 0.2
        poll()
        let nextDone = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        check("a capture that never returns holds one pass, frees the slot, and lets Space 3 send next",
              started && busyWhileHanging && stillSingle && freed && nextDone
                && starts.withLock { $0 } == [2, 3] && sent == [3])
    }

    // 3. Neighbour: every window of a Space is slow — Pass 1 ends on the first timeout and Pass 2 sends Space 3.
    do {
        let starts = LockedBox<[CGWindowID]>([])
        var clock: TimeInterval = 200
        let shotTimeout: TimeInterval = 0.15
        func slowWindow(_ id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                await boundedSyntheticShot(timeout: shotTimeout) { done in
                    starts.withLock { $0.append(id) }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.45) { done((200, 40, 40)) }
                }
            }
        }
        let fastWindow = MirrorSpacePreviewEngine.SourceWindow(id: 301, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
            await boundedSyntheticShot(timeout: shotTimeout) { done in
                starts.withLock { $0.append(301) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { done((0, 200, 60)) }
            }
        }
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { [slowWindow(201), slowWindow(202), slowWindow(203), fastWindow] },
            minimized: { _ in [] },
            spaces: { $0 == 301 ? ["3"] : ["2"] },
            now: { clock }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: ["1", "2", "3"], streamed: true)
        var sent: [UInt64] = []
        func poll() {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clock, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
        }

        let t0 = ProcessInfo.processInfo.systemUptime
        poll()
        let pass1Done = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let pass1Duration = ProcessInfo.processInfo.systemUptime - t0
        let afterPass1 = starts.withLock { $0 }
        clock += 0.2
        poll()
        let pass2Done = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        check("when every window of a Space is slow, one timeout ends the pass and Space 3 sends next",
              pass1Done && pass2Done && pass1Duration < 0.35
                && afterPass1 == [201] && starts.withLock { $0 } == [201, 301] && sent == [3])
    }

    // 4. Neighbour: the grant moves while a screenshot is pending (with reset, and with live flipping false).
    do {
        let starts = LockedBox<[CGWindowID]>([])
        var clock: TimeInterval = 300
        let shotTimeout: TimeInterval = 0.15
        let displayA = UUID().uuidString.lowercased()
        let displayB = UUID().uuidString.lowercased()
        let deskA = MirrorSpacePreviewEngine.Desk(displayUUID: displayA, bounds: bounds, current: "1",
                                                  ids: ["1", "2"], streamed: true)
        let deskB = MirrorSpacePreviewEngine.Desk(displayUUID: displayB, bounds: bounds, current: "10",
                                                  ids: ["10", "11"], streamed: true)
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: {
                [
                    MirrorSpacePreviewEngine.SourceWindow(id: 20, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                        await boundedSyntheticShot(timeout: shotTimeout) { done in
                            starts.withLock { $0.append(20) }
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) { done((220, 40, 40)) }
                        }
                    },
                    MirrorSpacePreviewEngine.SourceWindow(id: 21, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                        await boundedSyntheticShot(timeout: shotTimeout) { done in
                            starts.withLock { $0.append(21) }
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { done((0, 200, 60)) }
                        }
                    },
                ]
            },
            minimized: { _ in [] },
            spaces: { $0 == 20 ? ["2"] : ["11"] },
            now: { clock }
        ))
        let recipient = NSObject()
        var liveA = true
        var sent: [MirrorWorkspacePreview] = []
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clock, desks: [deskA],
                        live: { liveA }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded) } })
        let aStarted = await waitUntil({ starts.withLock { $0 } == [20] }, timeout: 1.0)
        // Grant moves from A to B while A's screenshot is still in flight.
        liveA = false
        engine.reset()
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clock, desks: [deskB],
                        live: { true }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded) } })
        let blockedDuringMove = engine.passInFlight && starts.withLock { $0 } == [20]
        let aRetired = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let aSentNothing = sent.isEmpty
        clock += 0.1
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clock, desks: [deskB],
                        live: { true }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded) } })
        let bDone = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        check("when the grant moves while a screenshot is pending, A sends nothing and B sends once free",
              aStarted && blockedDuringMove && aRetired && aSentNothing && bDone
                && starts.withLock { $0 } == [20, 21]
                && sent.count == 1 && sent[0].display == displayB && sent[0].space == 11)

        // Subcase without reset: live flips false while display B's shot is pending on a return to A.
        var liveB = true
        sent.removeAll()
        starts.withLock { $0.removeAll() }
        clock += 11
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clock, desks: [deskA],
                        live: { liveB }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded) } })
        let a2Started = await waitUntil({ starts.withLock { $0 } == [20] }, timeout: 1.0)
        liveB = false
        let a2Retired = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let a2SentNothing = sent.isEmpty
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clock, desks: [deskB],
                        live: { true }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded) } })
        let b2Done = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        check("when live turns false mid-screenshot without reset, the pending shot discards and the new grant sends",
              a2Started && a2Retired && a2SentNothing && b2Done
                && starts.withLock { $0 } == [20, 21]
                && sent.count == 1 && sent[0].display == displayB && sent[0].space == 11)
    }

    // 5. Neighbour: Mirror stops during a timeout — slot stays single, timeout discards without stamping,
    //    and restarting Mirror immediately captures Space 2 without waiting 10 s.
    do {
        let starts = LockedBox<[CGWindowID]>([])
        let hang = LockedBox<Bool>(true)
        var clock: TimeInterval = 400
        let shotTimeout: TimeInterval = 0.15
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: {
                [
                    MirrorSpacePreviewEngine.SourceWindow(id: 2, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                        await boundedSyntheticShot(timeout: shotTimeout) { done in
                            starts.withLock { $0.append(2) }
                            if !hang.withLock({ $0 }) {
                                DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { done((0, 120, 220)) }
                            }
                        }
                    },
                ]
            },
            minimized: { _ in [] },
            spaces: { _ in ["2"] },
            now: { clock }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: ["1", "2"], streamed: true)
        var live1 = true
        var sent: [UInt64] = []
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clock, desks: [desk],
                        live: { live1 }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
        let started = await waitUntil({ starts.withLock { $0 } == [2] }, timeout: 1.0)
        // Mirror stops mid-timeout.
        live1 = false
        engine.reset()
        let stillHeld = engine.passInFlight
        let stoppedDone = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        // Mirror starts again immediately (0.2 s later, well inside 10 s) with a fast window.
        hang.withLock { $0 = false }
        clock += 0.2
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clock, desks: [desk],
                        live: { true }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
        let restartedDone = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        check("when Mirror stops during a timeout, the stopped pass discards and a new Mirror pictures Space 2 immediately",
              started && stillHeld && stoppedDone && restartedDone
                && starts.withLock { $0 } == [2, 2] && sent == [2])
    }

    // 6. Item 2: Under a fixed allowed-application Mirror grant, windows of later-launched, recycled-pid,
    //    or ownerless applications are neither captured nor pictured, while an allowed application still is.
    do {
        let starts = LockedBox<[CGWindowID]>([])
        let allowedLaunch = Date(timeIntervalSince1970: 5_000)
        let oldLaunch = Date(timeIntervalSince1970: 5_100)
        let recycledLaunch = Date(timeIntervalSince1970: 5_200)
        let laterLaunch = Date(timeIntervalSince1970: 5_300)
        let included: [pid_t: Date] = [100: allowedLaunch, 150: oldLaunch]
        let running: [pid_t: Date] = [100: allowedLaunch, 150: recycledLaunch, 200: laterLaunch]

        func window(_ id: CGWindowID, pid: pid_t?, color: (UInt8, UInt8, UInt8)) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: pid, own: pid == 999, windowLayer: 0, frame: fullFrame) {
                starts.withLock { $0.append(id) }
                return MirrorSpacePreviews.solid(size: CGSize(width: 20, height: 20),
                                                 red: color.0, green: color.1, blue: color.2)
                    .map { .ready($0) } ?? .empty
            }
        }

        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: {
                [
                    // Disallowed later-launched app in front of allowed app on Space 2.
                    window(10, pid: 200, color: (220, 20, 20)),
                    window(11, pid: 100, color: (20, 200, 60)),
                    // Space 3: only disallowed later-launched app.
                    window(12, pid: 200, color: (220, 20, 20)),
                    // Space 4: recycled pid whose launch date no longer matches.
                    window(13, pid: 150, color: (220, 20, 20)),
                    // Space 5: window with no owning application.
                    window(14, pid: nil, color: (220, 20, 20)),
                ]
            },
            minimized: { _ in [] },
            spaces: { id in
                switch id {
                case 10, 11: return ["2"]
                case 12: return ["3"]
                case 13: return ["4"]
                case 14: return ["5"]
                default: return []
                }
            },
            now: { 500 }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: ["1", "2", "3", "4", "5"], streamed: true)
        var sent: [UInt64: MirrorWorkspacePreview] = [:]
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: 500, desks: [desk],
                        live: { true },
                        admitsApplication: { pid in
                            MirrorSpacePreviews.admitsWindow(pid: pid, ownPID: 999, includedApplications: included,
                                                             runningLaunchDate: { running[$0] })
                        },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent[decoded.space] = decoded } })
        let done = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let s2Pixel = sent[2].flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        let s3Pixel = sent[3].flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        let s4Pixel = sent[4].flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        let s5Pixel = sent[5].flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        check("fixed-list Mirror never captures disallowed, recycled-pid, or ownerless windows and still pictures allowed ones",
              done && starts.withLock { $0 } == [11]
                && s2Pixel.map { closeColor($0, 20, 200, 60) } == true
                && s3Pixel.map { closeColor($0, 44, 44, 46) } == true
                && s4Pixel.map { closeColor($0, 44, 44, 46) } == true
                && s5Pixel.map { closeColor($0, 44, 44, 46) } == true)
    }

    // 7. Item 2: Admission is evaluated live when each capture happens (an app that quits mid-pass
    //    before its shot is skipped, and one that quits during its shot is discarded).
    do {
        let starts = LockedBox<[CGWindowID]>([])
        let launch = Date(timeIntervalSince1970: 6_000)
        let included: [pid_t: Date] = [100: launch, 101: launch, 102: launch]
        var running: [pid_t: Date] = [100: launch, 101: launch, 102: launch]
        let leftFrame = CGRect(x: 0, y: 0, width: 30, height: 100)
        let midFrame = CGRect(x: 35, y: 0, width: 30, height: 100)
        let rightFrame = CGRect(x: 70, y: 0, width: 30, height: 100)

        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: {
                [
                    MirrorSpacePreviewEngine.SourceWindow(id: 30, pid: 100, own: false, windowLayer: 0, frame: leftFrame) {
                        starts.withLock { $0.append(30) }
                        // pid 101 terminates before its capture starts.
                        running.removeValue(forKey: 101)
                        return .ready(solid(20, 20, 20, 200, 60))
                    },
                    MirrorSpacePreviewEngine.SourceWindow(id: 31, pid: 101, own: false, windowLayer: 0, frame: midFrame) {
                        starts.withLock { $0.append(31) }
                        return .ready(solid(20, 20, 220, 20, 20))
                    },
                    MirrorSpacePreviewEngine.SourceWindow(id: 32, pid: 102, own: false, windowLayer: 0, frame: rightFrame) {
                        starts.withLock { $0.append(32) }
                        // pid 102 terminates while its capture is in flight.
                        running.removeValue(forKey: 102)
                        return .ready(solid(20, 20, 20, 60, 220))
                    },
                ]
            },
            minimized: { _ in [] },
            spaces: { _ in ["2"] },
            now: { 600 }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: ["1", "2"], streamed: true)
        var card: CGImage?
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: 600, desks: [desk],
                        live: { true },
                        admitsApplication: { pid in
                            MirrorSpacePreviews.admitsWindow(pid: pid, ownPID: 999, includedApplications: included,
                                                             runningLaunchDate: { running[$0] })
                        },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { card = decodeJPEG(decoded.jpeg) } })
        let done = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        // Display 100x100 fits centered in 208x132: offset.x = 38, fitted = 132x132.
        // Left window x in [0,30] -> card x ~ 57; mid x in [35,65] -> card x ~ 104; right x in [70,100] -> card x ~ 150.
        let leftPixel = card.map { sample($0, 57, 66) }
        let midPixel = card.map { sample($0, 104, 66) }
        let rightPixel = card.map { sample($0, 150, 66) }
        check("admission is re-evaluated when each capture happens: quit apps are neither captured nor drawn",
              done && starts.withLock { $0 } == [30, 32]
                && leftPixel.map { closeColor($0, 20, 200, 60) } == true
                && midPixel.map { closeColor($0, 44, 44, 46) } == true
                && rightPixel.map { closeColor($0, 44, 44, 46) } == true)
    }

    // 8. Item 2: Normal Mirror (excluding only own process) still pictures later-launched apps and excludes own pid.
    do {
        let starts = LockedBox<[CGWindowID]>([])
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: {
                [
                    MirrorSpacePreviewEngine.SourceWindow(id: 40, pid: 999, own: true, windowLayer: 0, frame: fullFrame) {
                        starts.withLock { $0.append(40) }
                        return .ready(solid(20, 20, 220, 20, 20))
                    },
                    MirrorSpacePreviewEngine.SourceWindow(id: 41, pid: 200, own: false, windowLayer: 0, frame: fullFrame) {
                        starts.withLock { $0.append(41) }
                        return .ready(solid(20, 20, 20, 200, 60))
                    },
                ]
            },
            minimized: { _ in [] },
            spaces: { _ in ["2"] },
            now: { 700 }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: ["1", "2"], streamed: true)
        var card: CGImage?
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: 700, desks: [desk],
                        live: { true },
                        admitsApplication: { pid in
                            MirrorSpacePreviews.admitsWindow(pid: pid, ownPID: 999, includedApplications: nil,
                                                             runningLaunchDate: { _ in nil })
                        },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { card = decodeJPEG(decoded.jpeg) } })
        let done = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let pixel = card.map { sample($0, 104, 66) }
        check("normal Mirror without a fixed list still pictures later-launched apps and excludes own windows",
              done && starts.withLock { $0 } == [41] && pixel.map { closeColor($0, 20, 200, 60) } == true)
    }

    // 9. Reviewer's six-slow case through the production engine with the real 2 s ShotBudget.timeout:
    //    Spaces 2-7 return after 2.25 s, Space 8 after 10 ms. Space 8's card arrives within 7 passes
    //    even after Space 2 becomes due again, and no slow Space jumps ahead or violates its 10 s interval.
    do {
        let starts = LockedBox<[(id: CGWindowID, at: TimeInterval)]>([])
        let timeoutFinished = LockedBox<[CGWindowID: TimeInterval]>([:])
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

        func makeWindow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                let result = await boundedSyntheticShot(timeout: MirrorSpacePreviews.ShotBudget.timeout) { done in
                    starts.withLock { $0.append((id, ProcessInfo.processInfo.systemUptime)) }
                    let delay: TimeInterval = (2...7).contains(id) ? 2.25 : 0.01
                    let color: (UInt8, UInt8, UInt8) = id == 8 ? (20, 200, 60) : (200, 60, 40)
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                        done(color)
                    }
                }
                if result.hung {
                    timeoutFinished.withLock { if $0[id] == nil { $0[id] = now() } }
                }
                return result
            }
        }

        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { (2...8).map { makeWindow(id: CGWindowID($0)) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: now
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: (1...8).map(String.init), streamed: true)
        var sent: [MirrorWorkspacePreview] = []
        var card8Pass: Int?
        for passNumber in 1...7 {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: now(), desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: {
                                if let decoded = MirrorWorkspacePreview.decode($0) {
                                    sent.append(decoded)
                                    if decoded.space == 8 && card8Pass == nil { card8Pass = passNumber }
                                }
                            })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 3.5)
            precondition(ended)
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let requested = starts.withLock { $0 }
        let ids = requested.map(\.id)
        let ends = timeoutFinished.withLock { $0 }
        let allDue = Set((2...8).map(CGWindowID.init))
        let intervalsHeld = {
            var seen = Set<CGWindowID>()
            for entry in requested {
                if !seen.insert(entry.id).inserted {
                    guard let firstEnd = ends[entry.id],
                          entry.at - firstEnd >= MirrorSpacePreviews.refreshInterval - 0.05 else {
                        return false
                    }
                }
            }
            return true
        }()
        let card8Pixel = sent.first(where: { $0.space == 8 }).flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        check("reviewer six-slow case (real 2 s budget): Space 8's card arrives within 7 passes without starvation",
              card8Pass != nil && card8Pass! <= 7
                && card8Pixel.map { closeColor($0, 20, 200, 60) } == true
                && fairBeforeRepeat(ids, allDue: allDue)
                && intervalsHeld)
    }

    // 10. K slow Spaces before one healthy Space for K = 1, 3, 6, and 7:
    //     each healthy card arrives within K+1 passes, and no slow Space is retried before every other
    //     due Space had its turn or before its own 10 s interval.
    for k in [1, 3, 6, 7] {
        let slowRange = 2...(k + 1)
        let healthyID = CGWindowID(k + 2)
        let clockBox = LockedBox<TimeInterval>(1_000)
        let starts = LockedBox<[(id: CGWindowID, at: TimeInterval)]>([])
        let timeoutEnds = LockedBox<[CGWindowID: TimeInterval]>([:])
        let shotTimeout: TimeInterval = 0.05

        func makeWindow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                let result = await boundedSyntheticShot(timeout: shotTimeout, onTimeout: {
                    clockBox.withLock { $0 += MirrorSpacePreviews.ShotBudget.timeout }
                }) { done in
                    let t = clockBox.withLock { $0 }
                    starts.withLock { $0.append((id, t)) }
                    let isSlow = slowRange.contains(Int(id))
                    let delay: TimeInterval = isSlow ? 0.15 : 0.005
                    let color: (UInt8, UInt8, UInt8) = isSlow ? (200, 60, 40) : (20, 200, 60)
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done(color) }
                }
                if result.hung {
                    let t = clockBox.withLock { $0 }
                    timeoutEnds.withLock { if $0[id] == nil { $0[id] = t } }
                }
                return result
            }
        }

        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { (2...(k + 2)).map { makeWindow(id: CGWindowID($0)) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clockBox.withLock { $0 } }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: (1...(k + 2)).map(String.init), streamed: true)
        var sent: [MirrorWorkspacePreview] = []
        var healthyPass: Int?
        for passNumber in 1...(k + 1) {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: {
                                if let decoded = MirrorWorkspacePreview.decode($0) {
                                    sent.append(decoded)
                                    if decoded.space == UInt64(healthyID) && healthyPass == nil { healthyPass = passNumber }
                                }
                            })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
            precondition(ended)
            clockBox.withLock { $0 += 0.1 }
        }
        let requested = starts.withLock { $0 }
        let ids = requested.map(\.id)
        let ends = timeoutEnds.withLock { $0 }
        let allDue = Set((2...(k + 2)).map(CGWindowID.init))
        let intervalsHeld = {
            var seen = Set<CGWindowID>()
            for entry in requested {
                if !seen.insert(entry.id).inserted {
                    guard let firstEnd = ends[entry.id],
                          entry.at - firstEnd >= MirrorSpacePreviews.refreshInterval else {
                        return false
                    }
                }
            }
            return true
        }()
        let pixel = sent.first(where: { $0.space == UInt64(healthyID) }).flatMap { decodeJPEG($0.jpeg) }.map { sample($0, 104, 66) }
        check("K=\(k) slow Spaces before one healthy Space: healthy card arrives within \(k + 1) passes with fair order",
              healthyPass != nil && healthyPass! <= k + 1
                && pixel.map { closeColor($0, 20, 200, 60) } == true
                && fairBeforeRepeat(ids, allDue: allDue)
                && intervalsHeld)
    }

    // 10b. Delayed-poll check for K = 3: even if 11 s pass after Pass 1 (so Space 2 is due again at Pass 2),
    //      Spaces 3, 4, and healthy Space 5 still take their turns before Space 2 is retried.
    do {
        let clockBox = LockedBox<TimeInterval>(1_500)
        let starts = LockedBox<[CGWindowID]>([])
        let shotTimeout: TimeInterval = 0.05
        func makeWindow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                await boundedSyntheticShot(timeout: shotTimeout, onTimeout: {
                    clockBox.withLock { $0 += MirrorSpacePreviews.ShotBudget.timeout }
                }) { done in
                    starts.withLock { $0.append(id) }
                    let delay: TimeInterval = id <= 4 ? 0.15 : 0.005
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done((20, 200, 60)) }
                }
            }
        }
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { (2...5).map { makeWindow(id: CGWindowID($0)) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clockBox.withLock { $0 } }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: ["1", "2", "3", "4", "5"], streamed: true)
        var sent: [UInt64] = []
        for passNumber in 1...4 {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
            precondition(ended)
            // After Pass 1, jump 11 s so Space 2 is already past its 10 s interval.
            clockBox.withLock { $0 += (passNumber == 1 ? 11.0 : 0.1) }
        }
        let ids = starts.withLock { $0 }
        check("K=3 with delayed poll past Space 2's interval still gives 3, 4, and 5 a turn before retrying Space 2",
              ids == [2, 3, 4, 5, 2] && sent == [5]
                && fairBeforeRepeat(ids, allDue: [2, 3, 4, 5]))
    }

    // 11. Neighbour: every Space slow (7 slow Spaces, 2 full rounds) — each tried in turn, nothing sent,
    //     every pass stays bounded to one timed-out capture, and intervals hold.
    do {
        let clockBox = LockedBox<TimeInterval>(2_000)
        let starts = LockedBox<[(id: CGWindowID, at: TimeInterval)]>([])
        let firstEnd = LockedBox<[CGWindowID: TimeInterval]>([:])
        let shotTimeout: TimeInterval = 0.04
        func makeSlow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                let result = await boundedSyntheticShot(timeout: shotTimeout, onTimeout: {
                    clockBox.withLock { $0 += MirrorSpacePreviews.ShotBudget.timeout }
                }) { done in
                    let t = clockBox.withLock { $0 }
                    starts.withLock { $0.append((id, t)) }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { done((200, 60, 40)) }
                }
                if result.hung {
                    let t = clockBox.withLock { $0 }
                    firstEnd.withLock { if $0[id] == nil { $0[id] = t } }
                }
                return result
            }
        }
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { (2...8).map { makeSlow(id: CGWindowID($0)) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clockBox.withLock { $0 } }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: (1...8).map(String.init), streamed: true)
        var sent: [UInt64] = []
        var allBounded = true
        for _ in 1...14 {
            let beforeCount = starts.withLock { $0.count }
            let wallStart = ProcessInfo.processInfo.systemUptime
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
            let wallElapsed = ProcessInfo.processInfo.systemUptime - wallStart
            let passCaptures = starts.withLock { $0.count } - beforeCount
            if !ended || passCaptures != 1 || wallElapsed >= 0.35 { allBounded = false }
            clockBox.withLock { $0 += 0.1 }
        }
        let requested = starts.withLock { $0 }
        let ids = requested.map(\.id)
        let ends = firstEnd.withLock { $0 }
        let expected: [CGWindowID] = [2, 3, 4, 5, 6, 7, 8, 2, 3, 4, 5, 6, 7, 8]
        let intervalsOK = requested.count == 14 && (0..<7).allSatisfy { idx in
            let second = requested[idx + 7]
            guard let end = ends[second.id] else { return false }
            return second.at - end >= MirrorSpacePreviews.refreshInterval
        }
        check("when every Space is slow, each is tried in turn across rounds, nothing sends, and every pass is bounded",
              ids == expected && sent.isEmpty && allBounded && intervalsOK)
    }

    // 12. Neighbour: slow Spaces become fast again — all cards arrive after their intervals.
    do {
        let clockBox = LockedBox<TimeInterval>(3_000)
        let slowBox = LockedBox<Bool>(true)
        let shotTimeout: TimeInterval = 0.04
        func colorFor(_ id: CGWindowID) -> (UInt8, UInt8, UInt8) {
            (UInt8(20 + Int(id) * 25), UInt8(220 - Int(id) * 20), 80)
        }
        func makeWindow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                await boundedSyntheticShot(timeout: shotTimeout, onTimeout: {
                    clockBox.withLock { $0 += MirrorSpacePreviews.ShotBudget.timeout }
                }) { done in
                    let isSlow = (2...7).contains(id) && slowBox.withLock { $0 }
                    let delay: TimeInterval = isSlow ? 0.15 : 0.005
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done(colorFor(id)) }
                }
            }
        }
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { (2...8).map { makeWindow(id: CGWindowID($0)) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clockBox.withLock { $0 } }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: (1...8).map(String.init), streamed: true)
        var sent: [UInt64: MirrorWorkspacePreview] = [:]
        for _ in 1...7 {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent[decoded.space] = decoded } })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
            precondition(ended)
            clockBox.withLock { $0 += 0.1 }
        }
        let only8WhileSlow = Set(sent.keys) == [8]
        // Slow Spaces recover; advance past all 10 s intervals and run one pass.
        slowBox.withLock { $0 = false }
        clockBox.withLock { $0 += 11.0 }
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                        live: { true }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent[decoded.space] = decoded } })
        let recovered = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let allPixelsMatch = (2...8).allSatisfy { id in
            let expected = colorFor(CGWindowID(id))
            guard let card = sent[UInt64(id)], let img = decodeJPEG(card.jpeg) else { return false }
            return closeColor(sample(img, 104, 66), expected.0, expected.1, expected.2)
        }
        check("when slow Spaces become fast again, all cards arrive with their pixels",
              only8WhileSlow && recovered && Set(sent.keys) == Set((2...8).map(UInt64.init)) && allPixelsMatch)
    }

    // 13. Neighbour: a Space removed from or added to the catalog between passes.
    do {
        let clockBox = LockedBox<TimeInterval>(4_000)
        let starts = LockedBox<[CGWindowID]>([])
        let shotTimeout: TimeInterval = 0.04
        let slowIDs: Set<CGWindowID> = [2, 3, 4, 5, 6, 7]
        func makeWindow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                await boundedSyntheticShot(timeout: shotTimeout, onTimeout: {
                    clockBox.withLock { $0 += MirrorSpacePreviews.ShotBudget.timeout }
                }) { done in
                    starts.withLock { $0.append(id) }
                    let delay: TimeInterval = slowIDs.contains(id) ? 0.15 : 0.005
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done((20, 200, 60)) }
                }
            }
        }
        var activeIDs: [CGWindowID] = [2, 3, 4, 5, 6, 7, 8]
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { activeIDs.map { makeWindow(id: $0) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clockBox.withLock { $0 } }
        ))
        let recipient = NSObject()
        let displayUUID = UUID().uuidString.lowercased()
        var sent: [UInt64] = []
        func runPass(spaceIDs: [String]) async {
            let desk = MirrorSpacePreviewEngine.Desk(displayUUID: displayUUID, bounds: bounds,
                                                     current: "1", ids: spaceIDs, streamed: true)
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
            precondition(ended)
        }

        // Pass 1 times out on Space 2; Pass 2 times out on Space 3.
        await runPass(spaceIDs: ["1", "2", "3", "4", "5", "6", "7", "8"])
        clockBox.withLock { $0 += 0.1 }
        await runPass(spaceIDs: ["1", "2", "3", "4", "5", "6", "7", "8"])
        // Remove Space 3 (the Space just attempted) and jump 11 s so Space 2 is due again.
        activeIDs = [2, 4, 5, 6, 7, 8]
        clockBox.withLock { $0 += 11.0 }
        for _ in 1...5 {
            await runPass(spaceIDs: ["1", "2", "4", "5", "6", "7", "8"])
            clockBox.withLock { $0 += 0.1 }
        }
        let afterRemoveStarts = starts.withLock { $0 }
        let removeOK = afterRemoveStarts.prefix(7) == [2, 3, 4, 5, 6, 7, 8] && sent == [8]

        // Now add Space 9 (healthy, never attempted) while slow Spaces 2..7 are all due again.
        activeIDs = [2, 4, 5, 6, 7, 8, 9]
        clockBox.withLock { $0 += 11.0 }
        let beforeAddCount = starts.withLock { $0.count }
        await runPass(spaceIDs: ["1", "2", "4", "5", "6", "7", "8", "9"])
        let addedPassStarts = Array(starts.withLock { $0 }[beforeAddCount...])
        check("removing the last-attempted Space does not reset fairness, and a newly added Space runs ahead of slow Spaces",
              removeOK && addedPassStarts.first == 9 && sent.contains(9))
    }

    // 14. Neighbour: the current Space changes — the former current Space at the tail of the catalog
    //     (first never attempted, then older than slow Spaces) runs ahead of earlier due slow Spaces,
    //     and the new current Space is skipped.
    do {
        let clockBox = LockedBox<TimeInterval>(5_000)
        let starts = LockedBox<[CGWindowID]>([])
        let shotTimeout: TimeInterval = 0.04
        let slowIDs: Set<CGWindowID> = [1, 2, 3, 4, 5, 6]
        func makeWindow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                await boundedSyntheticShot(timeout: shotTimeout, onTimeout: {
                    clockBox.withLock { $0 += MirrorSpacePreviews.ShotBudget.timeout }
                }) { done in
                    starts.withLock { $0.append(id) }
                    let delay: TimeInterval = slowIDs.contains(id) ? 0.15 : 0.005
                    let color: (UInt8, UInt8, UInt8) = id == 8 ? (40, 120, 230) : (20, 200, 60)
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done(color) }
                }
            }
        }
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { (1...8).map { makeWindow(id: CGWindowID($0)) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clockBox.withLock { $0 } }
        ))
        let recipient = NSObject()
        let displayUUID = UUID().uuidString.lowercased()
        var sent: [UInt64] = []
        func runPass(current: String) async {
            let desk = MirrorSpacePreviewEngine.Desk(displayUUID: displayUUID, bounds: bounds,
                                                     current: current, ids: (1...8).map(String.init), streamed: true)
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
            precondition(ended)
        }

        // Run 7 passes with Space 8 (tail of catalog) current: Space 7 arrives and 1..6 all have attempt stamps.
        for _ in 1...7 {
            await runPass(current: "8")
            clockBox.withLock { $0 += 0.1 }
        }
        // Switch current Space from 8 to 7 while earlier slow Spaces 1..6 are all due again.
        clockBox.withLock { $0 += 11.0 }
        let beforeSwitch1 = starts.withLock { $0.count }
        await runPass(current: "7")
        let passAfterSwitch1 = Array(starts.withLock { $0 }[beforeSwitch1...])
        let firstSwitchOK = passAfterSwitch1.first == 8 && !passAfterSwitch1.contains(7) && sent.contains(8)

        // Now Space 8 has an attempt stamp. Switch back to 8 for 5 slow passes so every slow Space 1..6
        // has a newer attempt stamp than Space 8, then switch current to 7 again: Space 8's older stamp
        // still runs ahead of all 6 earlier slow Spaces.
        for _ in 1...5 {
            clockBox.withLock { $0 += 11.0 }
            await runPass(current: "8")
        }
        clockBox.withLock { $0 += 11.0 }
        let beforeSwitch2 = starts.withLock { $0.count }
        await runPass(current: "7")
        let passAfterSwitch2 = Array(starts.withLock { $0 }[beforeSwitch2...])
        check("when the current Space changes, the former current Space runs ahead of slow Spaces and the new current is skipped",
              firstSwitchOK && passAfterSwitch2.first == 8 && !passAfterSwitch2.contains(7))
    }

    // 15. Neighbour: Mirror stops and starts again — no stale attempt order or cooldown blocks the new grant.
    do {
        let clockBox = LockedBox<TimeInterval>(6_000)
        let starts = LockedBox<[CGWindowID]>([])
        let slowBox = LockedBox<Bool>(true)
        let shotTimeout: TimeInterval = 0.04
        func makeWindow(id: CGWindowID) -> MirrorSpacePreviewEngine.SourceWindow {
            MirrorSpacePreviewEngine.SourceWindow(id: id, pid: 100, own: false, windowLayer: 0, frame: fullFrame) {
                await boundedSyntheticShot(timeout: shotTimeout, onTimeout: {
                    clockBox.withLock { $0 += MirrorSpacePreviews.ShotBudget.timeout }
                }) { done in
                    starts.withLock { $0.append(id) }
                    let isSlow = (2...7).contains(id) && slowBox.withLock { $0 }
                    let delay: TimeInterval = isSlow ? 0.15 : 0.005
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done((20, 200, 60)) }
                }
            }
        }
        let engine = MirrorSpacePreviewEngine(environment: .init(
            windows: { (2...8).map { makeWindow(id: CGWindowID($0)) } },
            minimized: { _ in [] },
            spaces: { [String($0)] },
            now: { clockBox.withLock { $0 } }
        ))
        let recipient = NSObject()
        let desk = MirrorSpacePreviewEngine.Desk(displayUUID: UUID().uuidString.lowercased(), bounds: bounds,
                                                 current: "1", ids: (1...8).map(String.init), streamed: true)
        var sent: [UInt64] = []
        for _ in 1...3 {
            engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                            locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                            live: { true }, admitsApplication: { _ in true },
                            send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
            let ended = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
            precondition(ended)
            clockBox.withLock { $0 += 0.1 }
        }
        let beforeStop = starts.withLock { $0 }
        // Mirror stops, slow Spaces are now healthy, and Mirror restarts 0.2 s later (well inside 10 s).
        engine.reset()
        slowBox.withLock { $0 = false }
        clockBox.withLock { $0 += 0.2 }
        let beforeRestartCount = starts.withLock { $0.count }
        engine.consider(recipient: ObjectIdentifier(recipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                        live: { true }, admitsApplication: { _ in true },
                        send: { if let decoded = MirrorWorkspacePreview.decode($0) { sent.append(decoded.space) } })
        let restartedDone = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let afterRestartStarts = Array(starts.withLock { $0 }[beforeRestartCount...])
        // Also verify switching directly to a new recipient clears stale attempt order without an explicit reset.
        slowBox.withLock { $0 = true }
        let otherRecipient = NSObject()
        let beforeSwitch = starts.withLock { $0.count }
        engine.consider(recipient: ObjectIdentifier(otherRecipient), flagged: true, holdsGrant: true,
                        locked: false, switching: false, now: clockBox.withLock { $0 }, desks: [desk],
                        live: { true }, admitsApplication: { _ in true },
                        send: { _ in })
        let switchedDone = await waitUntil({ !engine.passInFlight }, timeout: 1.0)
        let afterSwitchStarts = Array(starts.withLock { $0 }[beforeSwitch...])
        check("when Mirror stops and starts again, stale attempt order and cooldowns are cleared for the new grant",
              beforeStop == [2, 3, 4] && restartedDone
                && afterRestartStarts == [2, 3, 4, 5, 6, 7, 8]
                && sent == [2, 3, 4, 5, 6, 7, 8]
                && switchedDone && afterSwitchStarts == [2])
    }
}

func mirrorGate() -> (ScopedPublication, ObjectIdentifier, UUID) {
    let publication = ScopedPublication()
    let recipient = ObjectIdentifier(NSObject())
    let generation = UUID()
    let epoch = UUID()
    publication.prepare(.init(generation: generation, recipient: recipient, clipboard: false,
                              microphone: false, mirrorDisplay: 1))
    precondition(publication.bindCapture(epoch, generation: generation))
    precondition(publication.activateCapture(epoch, generation: generation))
    return (publication, recipient, generation)
}

func paintSplit() -> CGImage {
    let context = CGContext(data: nil, width: 30, height: 10, bitsPerComponent: 8, bytesPerRow: 30 * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
    context.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [0, 0, 1, 1])!)
    context.fill(CGRect(x: 0, y: 0, width: 30, height: 10))
    context.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [1, 0, 0, 1])!)
    context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
    return context.makeImage()!
}

print(fails == 0 ? "ALL PASS (\(passes) checks)" : "\(fails) FAILED of \(passes + fails)")
exit(Int32(min(fails, 100)))
