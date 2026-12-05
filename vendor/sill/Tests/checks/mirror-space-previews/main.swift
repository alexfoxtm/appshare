import CoreGraphics
import Foundation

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
