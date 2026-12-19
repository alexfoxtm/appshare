import Foundation

// Offline synthetic-packet probe for HomeTerminalWire. It opens no socket,
// starts no shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalWire.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalWireProbe.swift \
//     -o /tmp/HomeTerminalWireProbe && /tmp/HomeTerminalWireProbe

@main
private struct HomeTerminalWireProbe {
  private static let G = "a1111111-1111-4111-8111-111111111111"
  private static let N = "b2222222-2222-4222-8222-222222222222"
  private static let A = "c3333333-3333-4333-8333-333333333333"
  private static let U = "d4444444-4444-4444-8444-444444444444"
  private static let L = "e5555555-5555-4555-8555-555555555555"
  private static let zero = "00000000-0000-0000-0000-000000000000"

  static func main() {
    hello()
    catalog()
    waitingLists()
    delivery()
    resizeOrdering()
    resizeInterleave()
    inputQueue()
    frames()
    filter()
    print("PASS terminal hello, strict catalog phases, waiting lists, delivery policy, resize interleave, pending input queue, kind 210 bounds, output filter")
  }

  private static func data(_ text: String) -> Data { Data(text.utf8) }

  private static func hello() {
    let encoded = try! JSONEncoder().encode(
      HomeTerminalHello(appVersion: "1.2", build: "42", device: "iPhone"))
    let json = try! JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    precondition(Set(json.keys) == ["appVersion", "build", "protocol", "device", "viewerModes", "terminalConsent"])
    precondition(json["protocol"] as? Int == 1)
    precondition(json["viewerModes"] as? Int == 1)
    precondition(json["terminalConsent"] as? Int == 1)
    precondition(json["singleWindow"] == nil && json["macTerminal"] == nil)
  }

  private static func base(viewerModes: String, macName: String = "Example", launch: String? = L) -> String {
    let launchField = launch.map { "\"launchID\":\"\($0)\"," } ?? ""
    return "{\"macName\":\"\(macName)\",\"protocol\":1,\"scopedWindow\":true,\(launchField)\"active\":{\"none\":{}},\"windows\":[],\"viewerModes\":\(viewerModes)}"
  }

  private static func offered(_ generation: String = G) -> String {
    base(viewerModes: "{\"generation\":\"\(generation)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}")
  }

  private static func pending(_ generation: String = N, request: String = G) -> String {
    base(viewerModes: "{\"generation\":\"\(generation)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"pending\",\"request\":\"\(request)\"}}")
  }

  private static func granted(_ generation: String = A, request: String = G, attachment: String = U) -> String {
    base(viewerModes: "{\"generation\":\"\(generation)\",\"offered\":[\"terminal\"],\"active\":\"terminal\",\"terminalConsent\":{\"version\":1,\"phase\":\"granted\",\"request\":\"\(request)\",\"attachment\":\"\(attachment)\"}}")
  }

  private static func rejects(_ json: String, _ label: String) {
    precondition(HomeTerminalCatalog.parse(data(json)) == nil, "accepted \(label)")
  }

  private static func catalog() {
    let offer = HomeTerminalCatalog.parse(data(offered()))
    precondition(offer?.generation == G)
    precondition(offer?.launchID == L)
    precondition(offer?.consent == HomeTerminalCatalog.Consent.offered)

    let pendingCatalog = HomeTerminalCatalog.parse(data(pending()))
    precondition(pendingCatalog?.generation == N)
    precondition(pendingCatalog?.consent == HomeTerminalCatalog.Consent.pending(request: G))

    let grantedCatalog = HomeTerminalCatalog.parse(data(granted()))
    precondition(grantedCatalog?.generation == A)
    precondition(grantedCatalog?.consent == HomeTerminalCatalog.Consent.granted(request: G, attachment: U))

    let noLaunch = base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}", launch: nil)
    rejects(noLaunch, "missing launchID")
    rejects(base(viewerModes: "{\"generation\":\"\(L)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "launch equals generation")
    rejects(base(viewerModes: "{\"generation\":\"\(N)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"pending\",\"request\":\"\(L)\"}}"), "launch equals request")
    rejects(base(viewerModes: "{\"generation\":\"\(A)\",\"offered\":[\"terminal\"],\"active\":\"terminal\",\"terminalConsent\":{\"version\":1,\"phase\":\"granted\",\"request\":\"\(G)\",\"attachment\":\"\(L)\"}}"), "launch equals attachment")

    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}", launch: L.uppercased()), "uppercase launchID")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"mirror\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "mirror offer")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\",\"mirror\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "mixed offer")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"singleWindow\":{\"version\":1,\"phase\":\"offered\"},\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "singleWindow")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"active\":\"terminal\",\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "active on offer")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"note\":\"x\",\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "note")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":2,\"phase\":\"offered\"}}"), "version 2")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1.0,\"phase\":\"offered\"}}"), "fraction")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":null}}"), "null phase")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"unknown\"}}"), "unknown phase")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"pending\"}}"), "pending without request")
    rejects(base(viewerModes: "{\"generation\":\"\(N)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"pending\",\"request\":\"\(N)\"}}"), "request equals generation")
    rejects(base(viewerModes: "{\"generation\":\"\(A)\",\"offered\":[\"terminal\"],\"active\":\"mirror\",\"terminalConsent\":{\"version\":1,\"phase\":\"granted\",\"request\":\"\(G)\",\"attachment\":\"\(U)\"}}"), "mirror active on grant")
    rejects(base(viewerModes: "{\"generation\":\"\(A)\",\"offered\":[\"terminal\"],\"active\":\"terminal\",\"terminalConsent\":{\"version\":1,\"phase\":\"granted\",\"request\":\"\(G)\"}}"), "grant without attachment")
    rejects(base(viewerModes: "{\"generation\":\"\(A)\",\"offered\":[\"terminal\"],\"active\":\"terminal\",\"terminalConsent\":{\"version\":1,\"phase\":\"granted\",\"request\":\"\(G)\",\"attachment\":\"\(G)\"}}"), "attachment equals request")
    rejects(base(viewerModes: "{\"generation\":\"\(G.uppercased())\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "uppercase")
    rejects(base(viewerModes: "{\"generation\":\"\(zero)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"phase\":\"offered\"}}"), "zero")
    rejects(base(viewerModes: "{\"generation\":\"\(G)\",\"offered\":[\"terminal\"],\"terminalConsent\":{\"version\":1,\"version\":1,\"phase\":\"offered\"}}"), "duplicate key")
    rejects(offered().replacingOccurrences(of: "\"windows\":[]", with: "\"windows\":[{}]"), "nonempty windows")
    rejects(offered().replacingOccurrences(of: "\"active\":{\"none\":{}}", with: "\"active\":{\"desktop\":{}}"), "desktop active")
    rejects(offered().replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":2"), "protocol 2")
    rejects(offered().replacingOccurrences(of: "\"scopedWindow\":true", with: "\"scopedWindow\":false"), "unscoped")
    rejects(offered().replacingOccurrences(of: "\"scopedWindow\":true", with: "\"scopedWindow\":true,\"macTerminal\":1"), "legacy macTerminal")
    rejects(offered().replacingOccurrences(of: "\"scopedWindow\":true", with: "\"scopedWindow\":true,\"hostVersion\":\"1.0\""), "host version")
    rejects(offered() + "{}", "trailing bytes")
  }

  private static func waitingLists() {
    let idle = "{\"macName\":\"Example\",\"protocol\":1,\"scopedWindow\":true,\"active\":{\"none\":{}},\"windows\":[]}"
    precondition(HomeTerminalCatalog.isWaitingList(data(idle)))
    precondition(HomeTerminalCatalog.isWaitingList(data(idle.replacingOccurrences(of: "\"windows\":[]", with: "\"windows\":[],\"locked\":false"))))
    precondition(!HomeTerminalCatalog.isWaitingList(data(idle.replacingOccurrences(of: "\"windows\":[]", with: "\"windows\":[],\"locked\":true"))))
    precondition(!HomeTerminalCatalog.isWaitingList(data(offered())))
    precondition(!HomeTerminalCatalog.isWaitingList(data(idle.replacingOccurrences(of: "\"active\":{\"none\":{}}", with: "\"active\":{\"desktop\":{}}"))))
    precondition(!HomeTerminalCatalog.isWaitingList(data(idle.replacingOccurrences(of: "\"windows\":[]", with: "\"windows\":[{\"id\":1}]"))))
    // The 329 host's real idle list: inert fields only.
    let inert = "{\"macName\":\"Example\",\"protocol\":1,\"hostVersion\":\"0.4.0\",\"launchID\":\"\(L.uppercased())\",\"scopedWindow\":true,\"active\":{\"none\":{}},\"windows\":[],\"pointerTilt\":1,\"scopedViewport\":1}"
    precondition(HomeTerminalCatalog.isWaitingList(data(inert)))
    precondition(!HomeTerminalCatalog.isWaitingList(data(inert.replacingOccurrences(of: "\"pointerTilt\":1", with: "\"pointerTilt\":2"))))
    precondition(!HomeTerminalCatalog.isWaitingList(data(inert.replacingOccurrences(of: "\"scopedViewport\":1", with: "\"scopedViewport\":0"))))
    precondition(!HomeTerminalCatalog.isWaitingList(data(inert.replacingOccurrences(of: "\"windows\":[]", with: "\"windows\":[],\"viewerModes\":{}"))))
    precondition(!HomeTerminalCatalog.isWaitingList(data(inert.replacingOccurrences(of: "\"windows\":[]", with: "\"windows\":[],\"scopedWindowSwitch\":\"\(G)\""))))
    // A deeply nested value is refused before the scanner can recurse without bound.
    let deep = String(repeating: "[", count: HomeTerminalLimits.maxJSONDepth + 2)
      + String(repeating: "]", count: HomeTerminalLimits.maxJSONDepth + 2)
    precondition(!HomeTerminalJSON.isStrict(data(deep)))
    let bounded = String(repeating: "[", count: HomeTerminalLimits.maxJSONDepth)
      + String(repeating: "]", count: HomeTerminalLimits.maxJSONDepth)
    precondition(HomeTerminalJSON.isStrict(data(bounded)))
  }

  private static func delivery() {
    precondition(HomeTerminalDelivery.admits(wireKind: 2, terminalMode: true, pictureGranted: false))
    precondition(HomeTerminalDelivery.admits(wireKind: 22, terminalMode: true, pictureGranted: false))
    precondition(HomeTerminalDelivery.admits(wireKind: 210, terminalMode: true, pictureGranted: false))
    precondition(!HomeTerminalDelivery.admits(wireKind: 210, terminalMode: false, pictureGranted: false))
    precondition(!HomeTerminalDelivery.admits(wireKind: 0, terminalMode: true, pictureGranted: true))
    precondition(!HomeTerminalDelivery.admits(wireKind: 1, terminalMode: true, pictureGranted: true))
    precondition(!HomeTerminalDelivery.admits(wireKind: 18, terminalMode: true, pictureGranted: false))
    precondition(HomeTerminalDelivery.admits(wireKind: 0, terminalMode: false, pictureGranted: true))
    precondition(!HomeTerminalDelivery.admits(wireKind: 0, terminalMode: false, pictureGranted: false))
    // The Mac's pointer shape and its standard flag are display-only.
    precondition(HomeTerminalDelivery.admits(wireKind: 14, terminalMode: false, pictureGranted: false))
    precondition(HomeTerminalDelivery.admits(wireKind: 50, terminalMode: false, pictureGranted: false))
    precondition(!HomeTerminalDelivery.admits(wireKind: 14, terminalMode: true, pictureGranted: true))
    precondition(!HomeTerminalDelivery.admits(wireKind: 50, terminalMode: true, pictureGranted: true))
    precondition(!HomeTerminalDelivery.admits(wireKind: 14, terminalMode: false, filesMode: true, pictureGranted: true))
    precondition(
      HomeTerminalDelivery.admits(wireKind: 226, terminalMode: false, pictureGranted: false))
    precondition(!HomeTerminalDelivery.admits(wireKind: 226, terminalMode: true, pictureGranted: true))
  }

  private static func resizeOrdering() {
    let a = HomeTerminalGrid(cols: 80, rows: 24)
    let b = HomeTerminalGrid(cols: 100, rows: 30)
    // A committed, B queued, then A requested again: B is superseded, not sent last.
    precondition(HomeTerminalResize.decide(committed: a, pending: b, inFlight: nil, update: a) == .superseded)
    // While B is already in flight, A must be queued after it.
    precondition(HomeTerminalResize.decide(committed: a, pending: nil, inFlight: b, update: a) == .pending(a))
    // The same pending grid is not queued twice.
    precondition(HomeTerminalResize.decide(committed: a, pending: b, inFlight: nil, update: b) == .unchanged)
    precondition(HomeTerminalResize.decide(committed: a, pending: nil, inFlight: nil, update: b) == .pending(b))
  }

  private static func resizeInterleave() {
    let bound = HomeTerminalWriteInterleave.maxInputsBeforeResize
    // The bound fits inside one full input FIFO, so even a stalled drain of
    // 4 KiB chunks under the 64 KiB cap reaches the resize without waiting
    // out the queue.
    precondition(bound > 0)
    precondition(
      bound <= HomeTerminalLimits.maxPendingInputBytes / HomeTerminalLimits.maxChunkBytes)
    // No resize queued: input always wins, at any counter value.
    for count in [0, bound, bound + 64, Int.max / 2] {
      precondition(
        !HomeTerminalWriteInterleave.servesResize(hasInput: true, hasResize: false, inputsSinceResize: count))
      precondition(
        !HomeTerminalWriteInterleave.servesResize(hasInput: false, hasResize: false, inputsSinceResize: count))
    }
    // A resize with an empty input queue goes on the next frame, however long
    // the input run before it was.
    for count in [0, bound, bound + 64] {
      precondition(
        HomeTerminalWriteInterleave.servesResize(hasInput: false, hasResize: true, inputsSinceResize: count))
    }
    // Sustained input serves the resize within the bound: every counter below
    // it still prefers input, the bound itself and beyond prefer the resize.
    for count in 0..<bound {
      precondition(
        !HomeTerminalWriteInterleave.servesResize(hasInput: true, hasResize: true, inputsSinceResize: count))
    }
    precondition(
      HomeTerminalWriteInterleave.servesResize(hasInput: true, hasResize: true, inputsSinceResize: bound))
    precondition(
      HomeTerminalWriteInterleave.servesResize(hasInput: true, hasResize: true, inputsSinceResize: bound + 64))
    // A simulated drain behind continuous input: one resize pending from the
    // start must land exactly at the bound with input FIFO order intact, and
    // a permanently re-armed resize must recur every bound inputs after that.
    var served: [String] = []
    var inputs = (0..<3 * bound + 2).map { "in\($0)" }
    var resizePending = true
    var sinceResize = 0
    var inputOrder: [String] = []
    var steps = 0
    while !inputs.isEmpty || resizePending {
      steps += 1
      precondition(steps < 10_000, "the interleaved drain must terminate")
      let hasInput = !inputs.isEmpty
      if HomeTerminalWriteInterleave.servesResize(
        hasInput: hasInput, hasResize: resizePending, inputsSinceResize: sinceResize)
      {
        served.append("resize")
        sinceResize = 0
        // Sustained pressure: another resize is already waiting behind it,
        // so the pending flag stays set.
      } else {
        let next = inputs.removeFirst()
        served.append(next)
        inputOrder.append(next)
        sinceResize += 1
      }
      // The simulated writer always terminates: stop once every input drained
      // and one final resize landed after them.
      if inputs.isEmpty {
        if HomeTerminalWriteInterleave.servesResize(
          hasInput: false, hasResize: resizePending, inputsSinceResize: sinceResize)
        {
          served.append("resize")
          resizePending = false
        }
        break
      }
    }
    precondition(inputOrder == (0..<3 * bound + 2).map { "in\($0)" }, "input FIFO order must survive the interleave")
    let resizePositions = served.enumerated().compactMap { $0.element == "resize" ? $0.offset : nil }
    precondition(!resizePositions.isEmpty, "a pending resize must be serviced")
    precondition(resizePositions[0] == bound, "first resize lands within the bound")
    // Steady-state cadence is exactly one resize per bound inputs; the final
    // drain resize only closes the leftover tail, so it may come sooner.
    let gaps = zip(resizePositions, resizePositions.dropFirst()).map { $1 - $0 }
    for gap in gaps.dropLast() {
      precondition(gap == bound + 1, "sustained pressure recurs every bound inputs")
    }
    if let last = gaps.last {
      precondition(last <= bound + 1, "the trailing resize must not wait out the tail")
    }
  }

  private static func inputQueue() {
    var empty = HomeTerminalPendingInput()
    precondition(empty.isEmpty && empty.count == 0 && empty.bytes == 0)
    precondition(empty.popFirst() == nil)

    // Mixed-size FIFO order with exact byte accounting on every pop.
    var queue = HomeTerminalPendingInput()
    let first = Data([0x41])
    let second = Data([0x42, 0x43])
    let third = Data([0x44, 0x45, 0x46])
    queue.append(first)
    queue.append(second)
    queue.append(third)
    precondition(queue.count == 3 && queue.bytes == 6)
    precondition(queue.first == HomeTerminalPendingInput.Entry(bytes: first, isReply: false))
    precondition(queue.popFirst()?.bytes == first && queue.bytes == 5)
    precondition(queue.popFirst()?.bytes == second && queue.bytes == 3)
    precondition(queue.popFirst()?.bytes == third && queue.bytes == 0)
    precondition(queue.isEmpty && queue.count == 0)
    precondition(queue.popFirst() == nil)

    // A suspension drops queued user input but keeps the VT replies, in order:
    // they are protocol traffic for the same kept attachment.
    var mixed = HomeTerminalPendingInput()
    mixed.append(Data([0x01]))
    mixed.append(Data([0x02, 0x03]), isReply: true)
    mixed.append(Data([0x04]))
    mixed.append(Data([0x05]), isReply: true)
    precondition(mixed.bytes == 5)
    mixed.removeUserInput()
    precondition(mixed.count == 2 && mixed.bytes == 3)
    precondition(mixed.popFirst() == HomeTerminalPendingInput.Entry(bytes: Data([0x02, 0x03]), isReply: true))
    precondition(mixed.popFirst() == HomeTerminalPendingInput.Entry(bytes: Data([0x05]), isReply: true))
    precondition(mixed.popFirst() == nil && mixed.bytes == 0)
    // Nothing to keep: the queue is empty again and a later append is fresh.
    mixed.append(Data([0x06]))
    mixed.removeUserInput()
    precondition(mixed.isEmpty && mixed.bytes == 0)
    mixed.append(Data([0x07]), isReply: true)
    precondition(mixed.first?.isReply == true && mixed.bytes == 1)

    // A stalled-connection shape: thousands of tiny entries force repeated
    // compaction mid-drain. Order and byte counts must stay exact across it,
    // and the dead prefix must stay bounded instead of growing with pops.
    var stall = HomeTerminalPendingInput()
    let total = 5000
    for i in 0..<total { stall.append(Data([UInt8(i & 0xFF)])) }
    precondition(stall.bytes == total && stall.count == total)
    var expected = 0
    for _ in 0..<3000 {
      precondition(stall.popFirst()?.bytes == Data([UInt8(expected & 0xFF)]))
      expected += 1
    }
    precondition(stall.bytes == total - 3000 && stall.count == total - 3000)
    precondition(stall.head < 1000, "compaction must bound the dead prefix")
    for i in 0..<3000 { stall.append(Data([UInt8((total + i) & 0xFF)])) }
    precondition(stall.count == total && stall.bytes == total)
    while expected < total + 3000 {
      precondition(stall.popFirst()?.bytes == Data([UInt8(expected & 0xFF)]))
      expected += 1
    }
    precondition(stall.isEmpty && stall.bytes == 0 && stall.count == 0)
    precondition(stall.popFirst() == nil)

    // Consumed slots must release their chunks immediately. A stalled queue of
    // many large entries drains past the compaction threshold while the dead
    // prefix waits, so retained storage must track the live byte count, not the
    // sum of every chunk ever appended.
    var pressure = HomeTerminalPendingInput()
    let large = 4096
    let entries = 128
    for _ in 0..<entries { pressure.append(Data(repeating: 0x61, count: large)) }
    precondition(pressure.bytes == entries * large)
    precondition(pressure.retainedBytes == pressure.bytes)
    for _ in 0..<(entries - 1) {
      _ = pressure.popFirst()
      precondition(pressure.retainedBytes == pressure.bytes, "consumed slots must release their chunks")
    }
    _ = pressure.popFirst()
    precondition(pressure.isEmpty && pressure.bytes == 0 && pressure.retainedBytes == 0)

    // removeAll resets ordering and accounting exactly.
    var reset = HomeTerminalPendingInput()
    reset.append(Data(repeating: 0x61, count: 4096))
    reset.append(Data([0x62]))
    precondition(reset.bytes == 4097 && reset.count == 2)
    reset.removeAll()
    precondition(reset.isEmpty && reset.bytes == 0 && reset.count == 0 && reset.head == 0)
    precondition(reset.popFirst() == nil)
  }

  private static func frames() {
    let id = UUID(uuidString: U)!
    let open = HomeTerminalFrame(id: id, command: .open(columns: 120, rows: 40))
    let encoded = open.encoded()!
    precondition(encoded.count == 41)
    precondition(encoded[0] == 1)
    precondition(HomeTerminalFrame.decode(encoded, from: .viewer) == open)
    precondition(HomeTerminalFrame.decode(encoded, from: .host) == nil)
    precondition(HomeTerminalFrame(id: id, command: .open(columns: 1, rows: 40)).encoded() == nil)
    precondition(HomeTerminalFrame(id: id, command: .open(columns: 361, rows: 40)).encoded() == nil)
    precondition(HomeTerminalFrame(id: id, command: .open(columns: 120, rows: 1)).encoded() == nil)
    precondition(HomeTerminalFrame(id: id, command: .open(columns: 120, rows: 121)).encoded() == nil)
    precondition(HomeTerminalFrame(id: id, command: .resize(columns: 360, rows: 120)).encoded() != nil)

    let opened = HomeTerminalFrame(id: id, command: .opened)
    let openedWire = opened.encoded()!
    precondition(openedWire.count == 37)
    precondition(HomeTerminalFrame.decode(openedWire, from: .host) == opened)
    precondition(HomeTerminalFrame.decode(openedWire, from: .viewer) == nil)

    let chunk = Data(repeating: 0x61, count: 4096)
    let input = HomeTerminalFrame(id: id, command: .input(chunk))
    let inputWire = input.encoded()!
    precondition(inputWire.count == HomeTerminalLimits.maxFramePayloadBytes)
    precondition(HomeTerminalFrame.decode(inputWire, from: .viewer) == input)
    precondition(HomeTerminalFrame.decode(inputWire, from: .host) == nil)
    precondition(HomeTerminalFrame(id: id, command: .input(Data())).encoded() == nil)
    precondition(HomeTerminalFrame(id: id, command: .input(Data(repeating: 1, count: 4097))).encoded() == nil)

    let output = HomeTerminalFrame(id: id, command: .output(Data([0x68, 0x69])))
    precondition(HomeTerminalFrame.decode(output.encoded()!, from: .host) == output)

    let ended = HomeTerminalFrame(id: id, command: .ended(.exited))
    let endedWire = ended.encoded()!
    precondition(endedWire.count == 38)
    precondition(HomeTerminalFrame.decode(endedWire, from: .host) == ended)
    precondition(HomeTerminalFrame.decode(endedWire, from: .viewer) == nil)
    precondition(HomeTerminalFrame.decode(Data([7, 0xFF]), from: .host) == nil)

    let close = HomeTerminalFrame(id: id, command: .close)
    precondition(HomeTerminalFrame.decode(close.encoded()!, from: .viewer) == close)

    let short = Data(inputWire.prefix(36))
    precondition(HomeTerminalFrame.decode(short, from: .viewer) == nil)
    let long = inputWire + Data([0])
    precondition(HomeTerminalFrame.decode(long, from: .viewer) == nil)
    var uppercase = inputWire
    uppercase.replaceSubrange(1..<37, with: Data(U.uppercased().utf8))
    precondition(HomeTerminalFrame.decode(uppercase, from: .viewer) == nil)
    var wrongOperation = inputWire
    wrongOperation[0] = 2
    precondition(HomeTerminalFrame.decode(wrongOperation, from: .viewer) == nil)
  }

  private static func filter() {
    var filter = HomeTerminalOutputFilter()
    precondition(filter.filter(data("hello")) == Array("hello".utf8))
    // OSC 52 (clipboard) is discarded whole, even split across feeds.
    precondition(filter.filter(Data([0x1B, 0x5D, 0x35, 0x32, 0x3B])).isEmpty)
    precondition(filter.filter(data("Y2xpcGJvYXJk")).isEmpty)
    precondition(filter.filter(Data([0x07])).isEmpty)
    precondition(filter.filter(data("ok")) == Array("ok".utf8))
    // Ordinary SGR survives.
    precondition(filter.filter(Data([0x1B, 0x5B, 0x33, 0x31, 0x6D])) == [0x1B, 0x5B, 0x33, 0x31, 0x6D])
    // A split UTF-8 scalar is held until it completes.
    var split = HomeTerminalOutputFilter()
    precondition(split.filter(Data([0xC3])).isEmpty)
    precondition(split.filter(Data([0xA9])) == Array("é".utf8))
    // DCS (image/file) is dropped too.
    var dcs = HomeTerminalOutputFilter()
    precondition(dcs.filter(Data([0x1B, 0x50, 0x31, 0x3B])).isEmpty)
    precondition(dcs.filter(data("payload")).isEmpty)
    precondition(dcs.filter(Data([0x1B, 0x5C])).isEmpty)
    precondition(dcs.filter(data("after")) == Array("after".utf8))
  }
}
