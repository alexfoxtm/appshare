// Compile with ScopedSelectStroke.swift and ScopedSelectDragDriver.swift using
// -D SCOPED_SELECT_DRAG_FIXTURE and link the StreamProtocol module.
import CoreGraphics
import Foundation
import StreamProtocol

private typealias Point = ScopedSelectDrag.Point

private let grant = UUID(uuidString: "e432603c-741f-494a-b23f-7ddd7bd1d31f")!
private let strokeID = UUID(uuidString: "b55b0d83-c3ce-4da5-a4f5-67ba57e9d3be")!
private let points = [Point(x: 0.2, y: 0.2), Point(x: 0.4, y: 0.4), Point(x: 0.6, y: 0.6)]

private func stroke(_ samples: [Point] = points, heldMs: Int = 0) -> ScopedSelectDrag {
    ScopedSelectDrag(grant: grant, stroke: strokeID, points: samples, heldMs: heldMs)
}

private func check(_ condition: @autoclosure () -> Bool, _ description: String) {
    guard condition() else { fatalError("FAIL: \(description)") }
}

private func checkPayload() {
    let valid = stroke(heldMs: ScopedSelectDrag.maxHeldMs)
    let payload = valid.encoded()!
    check(ScopedSelectDrag.decode(payload) == valid, "valid payload round-trips")
    check(stroke([points[0]]).encoded() == nil, "one point is too few")
    check(stroke(Array(repeating: points[0], count: 65)).encoded() == nil, "65 points is too many")
    check(stroke(heldMs: -1).encoded() == nil && stroke(heldMs: 10_001).encoded() == nil, "hold duration is bounded")
    for invalid in [Point(x: .nan, y: 0), Point(x: 0, y: .infinity), Point(x: 1, y: 0), Point(x: 0, y: -0.01)] {
        check(stroke([points[0], invalid]).encoded() == nil, "invalid coordinate")
    }
    let malformedPair = Data("""
        {"grant":"\(valid.grant)","stroke":"\(valid.stroke)","points":[[0,0],[0,0,0]],"heldMs":0}
        """.utf8)
    check(ScopedSelectDrag.decode(malformedPair) == nil, "a point has exactly two coordinates")
    let uppercaseID = Data(String(decoding: payload, as: UTF8.self)
        .replacingOccurrences(of: valid.stroke, with: valid.stroke.uppercased()).utf8)
    check(ScopedSelectDrag.decode(uppercaseID) == nil, "requires a canonical lowercase stroke UUID")
    var padded = payload
    padded.append(Data(repeating: 0x20, count: ScopedSelectDrag.maxPayloadBytes - payload.count))
    check(ScopedSelectDrag.decode(padded) == valid, "accepts a 2048 byte payload")
    padded.append(0x20)
    check(ScopedSelectDrag.decode(padded) == nil, "rejects a 2049 byte payload before decoding")
}

private func checkRecorder() {
    let first = Point(x: 0.1, y: 0.2)
    let turn = Point(x: 0.5, y: 0.2)
    let last = Point(x: 0.5, y: 0.8)
    let size = CGSize(width: 1_000, height: 700)
    var record = ScopedSelectStroke(anchor: first, viewSize: size, beganAt: 10)!
    for i in 11..<50 { record.append(Point(x: Double(i) / 100, y: 0.2)) }
    record.append(turn)
    for i in 21..<80 { record.append(Point(x: 0.5, y: Double(i) / 100)) }
    record.append(last)
    record.append(Point(x: 1, y: 0.5))

    let finished = record.finish(grant: grant, at: 20)!
    check(finished.points.count == ScopedSelectDrag.maxPoints, "thins long paths to the point cap")
    check(finished.points.first == first && finished.points.last == last, "keeps the anchor and lift point")
    check(finished.points.contains(turn), "keeps the bend")
    check(finished.heldMs == 10_000 && finished.encoded() != nil, "a full stroke at the hold limit fits the payload")
    check(record.finish(grant: grant, at: 20) == nil, "a lift finishes only once")
    var expired = ScopedSelectStroke(anchor: first, viewSize: size, beganAt: 10)!
    expired.append(last)
    check(expired.finish(grant: grant, at: 20.001) == nil, "a hold over ten seconds is cancelled")
}

@MainActor
private final class Fixture: ScopedSelectDragEnvironment, ScopedSelectDragMouseSink {
    enum Event: Equatable {
        case down(CGPoint)
        case drag(CGPoint)
        case up(CGPoint)
    }

    enum Failure: CaseIterable { case target, localInput, pointer }

    let home = CGPoint(x: 90, y: 90)
    var now: TimeInterval = 0
    var events: [Event] = []
    var roles = ["AXStaticText", "AXWindow"]
    var failAfter: Int?
    var failure: Failure?
    var cursor = CGPoint(x: 90, y: 90)
    var checkedPoints = 0

    func canStart() -> Bool { true }
    func pause(for seconds: TimeInterval) { now += seconds }

    private func fails(_ check: Failure) -> Bool {
        failAfter == events.count && failure == check
    }

    func permits(point: CGPoint, anchor: Bool, until deadline: TimeInterval) -> Bool {
        checkedPoints += 1
        return !fails(.target) && (!anchor || ScopedSelectDragDriver.textAnchor(roles: roles))
    }

    func localInput(since start: TimeInterval) -> Bool { fails(.localInput) }

    func pointer() -> CGPoint? { fails(.pointer) ? nil : cursor }

    func warp(to point: CGPoint) -> Bool {
        cursor = point
        return true
    }

    func down(at point: CGPoint) -> Bool {
        events.append(.down(point))
        return true
    }

    func drag(to point: CGPoint, from previous: CGPoint) -> Bool {
        events.append(.drag(point))
        return true
    }

    func up(at point: CGPoint) { events.append(.up(point)) }
}

@MainActor
private func checkReplay() {
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    let payload = stroke().encoded()!
    let first = CGPoint(x: 20, y: 20), middle = CGPoint(x: 40, y: 40), last = CGPoint(x: 60, y: 60)

    let valid = Fixture()
    check(ScopedSelectDragDriver.replay(payload, grant: grant, frame: frame, environment: valid, mouse: valid),
          "valid stroke completes")
    check(valid.events == [.down(first), .drag(middle), .drag(last), .up(last)], "valid burst order")
    check(valid.cursor == valid.home, "completed burst restores the pointer")

    for cause in Fixture.Failure.allCases {
        let fixture = Fixture()
        fixture.failAfter = 2
        fixture.failure = cause
        check(!ScopedSelectDragDriver.replay(payload, grant: grant, frame: frame, environment: fixture, mouse: fixture),
              "burst stops on failed \(cause) check")
        check(fixture.events == [.down(first), .drag(middle), .up(middle)], "up is at last verified point")
        check(fixture.cursor == fixture.home, "aborted burst restores the pointer")
    }

    for roles in [["AXStaticText", "AXRow", "AXWindow"], ["AXImage", "AXWebArea", "AXWindow"],
                  ["AXSecureTextField", "AXWindow"], ["AXToolbar", "AXWindow"], ["AXTitleBar", "AXWindow"]] {
        let fixture = Fixture()
        fixture.roles = roles
        check(!ScopedSelectDragDriver.replay(payload, grant: grant, frame: frame, environment: fixture, mouse: fixture)
              && fixture.events.isEmpty, "non-text anchor posts nothing")
    }

    let mismatched = Fixture()
    check(!ScopedSelectDragDriver.replay(payload, grant: UUID(), frame: frame, environment: mismatched, mouse: mismatched)
          && mismatched.events.isEmpty && mismatched.checkedPoints == 0, "grant mismatch posts nothing")
}

checkPayload()
checkRecorder()
MainActor.assumeIsolated { checkReplay() }
print("Scoped select drag checks passed")
