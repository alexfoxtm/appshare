import Foundation

let a = ObjectIdentifier(NSObject.self), b = ObjectIdentifier(NSString.self), a2 = ObjectIdentifier(NSArray.self)
let keyA = Data([1]), keyB = Data([2])
var broker = WindowPickerBroker()
let date = WindowOwnerLaunch.launchServices(Date(timeIntervalSince1970: 1))
let one = WindowPickerBroker.Source(windowID: 11, pid: 7, launched: date, app: "Notes", title: "Synthetic one", bundleID: "x.notes")
let two = WindowPickerBroker.Source(windowID: 12, pid: 8, launched: date,
                                    app: String(repeating: "A", count: 400), title: "Synthetic\u{7}two", bundleID: "x.b")
let home = "home|lan|", away = "remote|internet|over the internet"

do {
    let session = HostViewerModeSession(singleWindow: 2)
    let offer = session.offer([.windows], at: 4).generation
    precondition(session.begin(.init(generation: offer, mode: .windows, singleWindow: 2), at: 4) != nil)
    session.sentPending(session.offer([.windows], at: 4))
    let choices = ["A", "B", "A", "B", "C"].map {
        ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: $0, title: "")
    }
    let icons = WindowIconSource.representatives(choices) { id in
        .init(pid: id == choices[3].id ? 8 : 7, launch: date)
    }
    precondition(icons.map(\.id) == [choices[0].id, choices[4].id])
    precondition(session.publishChoices(choices))
    let list = session.offer([.windows], at: 4)
    session.sentPending(list)
    let png = Data([137, 80, 78, 71, 13, 10, 26, 10]) + Data(repeating: 0, count: 16_384 - 8)
    let now = ContinuousClock.now
    func packet(_ id: String, viewer: ObjectIdentifier = a, bytes: Data, revision: UInt64 = 4,
                foreground: Bool = true, revoked: Bool = false, pending: Int = 0, ms: Int = 0) -> Data? {
        var data: Data?
        session.writeIcon(bytes, choice: id, to: viewer, at: revision, revoked: revoked,
                          foreground: foreground, pendingBytes: pending, now: now + .milliseconds(ms)) { data = $0 }
        return data
    }
    let first = choices[0].id, last = choices[4].id
    precondition(packet(first, bytes: png) == nil)
    precondition(session.requestIcons(offer: offer, generation: list.generation, viewer: a,
                                      at: 4, foreground: true) == choices)
    precondition(packet(first, viewer: b, bytes: png) == nil)
    precondition(packet(UUID().uuidString.lowercased(), bytes: png) == nil)
    precondition(packet(first, bytes: png, revoked: true) == nil)
    precondition(packet(first, bytes: png, revision: 5) == nil)
    precondition(packet(first, bytes: png, foreground: false) == nil)
    precondition(packet(first, bytes: png, pending: 1) == nil)
    precondition(packet(first, bytes: png + Data([0])) == nil)
    precondition(packet(first, bytes: png, ms: 21_000) == nil)
    let sent = packet(first, bytes: png)!
    precondition(StreamMessage.parseHeader(sent)?.kind == .pickerPreview)
    precondition(sent.dropFirst(StreamMessage.headerLength) == Data((offer + first).utf8) + png)
    precondition(packet(last, bytes: png, ms: 259) == nil)
    precondition(packet(first, bytes: png, ms: 260) == nil)
    precondition(session.chooseWindow(last, offer: offer, at: 4, foreground: true) != nil)
    precondition(packet(last, bytes: png, ms: 260) == nil)

    let many = HostViewerModeSession(singleWindow: 2)
    let manyOffer = many.offer([.windows], at: 4).generation
    precondition(many.begin(.init(generation: manyOffer, mode: .windows, singleWindow: 2), at: 4) != nil)
    many.sentPending(many.offer([.windows], at: 4))
    let apps = (0..<20).map { ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: "App \($0)", title: "") }
    precondition(many.publishChoices(apps))
    let manyList = many.offer([.windows], at: 4)
    many.sentPending(manyList)
    precondition(many.requestIcons(offer: manyOffer, generation: manyList.generation, viewer: a,
                                   at: 4, foreground: true) == apps)
    var total = 0
    for (n, app) in apps.enumerated() {
        many.writeIcon(png, choice: app.id, to: a, at: 4, revoked: false, foreground: true, pendingBytes: 0,
                       now: now + .milliseconds(260 * n)) { total += $0.count - StreamMessage.headerLength }
    }
    precondition(total == 15 * (72 + 16_384))
    print("Exact-window icons: unambiguous owners, one pending viewer, paced and bounded 215, pick and revoke fences.")
}

do {
    // Stills: one ask per drawn row, served in ask order from one queue, with the icons' viewer,
    // rate, byte total and 20 s deadline shared, and every refusal silent.
    let session = HostViewerModeSession(singleWindow: 2)
    let offer = session.offer([.windows], at: 4).generation
    precondition(session.begin(.init(generation: offer, mode: .windows, singleWindow: 2), at: 4) != nil)
    session.sentPending(session.offer([.windows], at: 4))
    let choices = ["A", "B", "C", "D"].map {
        ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: $0, title: "")
    }
    precondition(session.publishChoices(choices))
    let list = session.offer([.windows], at: 4)
    session.sentPending(list)
    let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
    let pngMagic = Data([137, 80, 78, 71, 13, 10, 26, 10])
    let now = ContinuousClock.now
    func ask(_ id: String, generation: String? = nil, viewer: ObjectIdentifier = a,
             askedOffer: String? = nil, foreground: Bool = true) -> Bool {
        session.requestStill(offer: askedOffer ?? offer, generation: generation ?? list.generation, choice: id,
                             viewer: viewer, at: 4, foreground: foreground)
    }
    func next(_ generation: String? = nil, viewer: ObjectIdentifier = a, revision: UInt64 = 4,
              foreground: Bool = true, ms: Int = 0) -> String? {
        session.nextStill(offer: offer, generation: generation ?? list.generation, viewer: viewer,
                          at: revision, foreground: foreground, now: now + .milliseconds(ms))
    }
    func still(_ id: String, viewer: ObjectIdentifier = a, revision: UInt64 = 4, foreground: Bool = true,
               revoked: Bool = false, pending: Int = 0, bytes: Data? = nil, ms: Int = 0) -> Data? {
        var data: Data?
        session.writeStill(bytes ?? jpeg, choice: id, to: viewer, at: revision, revoked: revoked,
                           foreground: foreground, pendingBytes: pending, now: now + .milliseconds(ms)) { data = $0 }
        return data
    }
    precondition(ask(choices[0].id))
    precondition(!ask(choices[0].id))                                    // one ask per choice
    precondition(!ask(choices[1].id, viewer: b))                         // one viewer
    precondition(!ask(choices[1].id, generation: offer))                 // not the live generation
    precondition(!ask(choices[1].id, askedOffer: list.generation))       // not the live offer
    precondition(!ask(UUID().uuidString.lowercased()))                   // never a frozen choice
    precondition(!ask(choices[1].id, foreground: false))
    precondition(next() == choices[0].id)                                // served in ask order
    precondition(next() == nil)                                         // nothing else queued
    precondition(ask(choices[1].id))
    precondition(still(choices[2].id) == nil)                            // never asked
    precondition(still(choices[0].id, viewer: b) == nil)
    precondition(still(choices[0].id, revoked: true) == nil)
    precondition(still(choices[0].id, revision: 5) == nil)               // a lock moves the revision
    precondition(still(choices[0].id, foreground: false) == nil)
    precondition(still(choices[0].id, pending: 1) == nil)
    precondition(still(choices[0].id, bytes: pngMagic) == nil)           // PNG is an icon, not a still
    precondition(still(choices[0].id, bytes: jpeg + Data(repeating: 0, count: 16_384)) == nil)
    precondition(still(choices[0].id, ms: 21_000) == nil)                // past the 20 s artwork deadline
    let sent = still(choices[0].id)!
    precondition(StreamMessage.parseHeader(sent)?.kind == .pickerPreview)
    precondition(sent.dropFirst(StreamMessage.headerLength) == Data((offer + choices[0].id).utf8) + jpeg)
    precondition(still(choices[0].id, ms: 260) == nil)                   // one still per choice
    precondition(still(choices[1].id, ms: 259) == nil)                   // the shared 260 ms rate
    let second = still(choices[1].id, ms: 260)!
    precondition(second.dropFirst(StreamMessage.headerLength) == Data((offer + choices[1].id).utf8) + jpeg)
    precondition(ask(choices[2].id))
    precondition(session.chooseWindow(choices[2].id, offer: offer, at: 4, foreground: true) != nil)
    precondition(next() == nil)                                        // a choose ends the queue
    precondition(!ask(choices[3].id))                                   // and every later ask
    precondition(still(choices[2].id, ms: 520) == nil)                  // and every later still

    // The byte total is shared with the icons and bounds one list: 15 maximum stills fit, the 16th does not.
    let budget = HostViewerModeSession(singleWindow: 2)
    let budgetOffer = budget.offer([.windows], at: 4).generation
    precondition(budget.begin(.init(generation: budgetOffer, mode: .windows, singleWindow: 2), at: 4) != nil)
    budget.sentPending(budget.offer([.windows], at: 4))
    let rows = (0..<16).map { ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: "App \($0)", title: "") }
    precondition(budget.publishChoices(rows))
    let budgetList = budget.offer([.windows], at: 4)
    budget.sentPending(budgetList)
    let maxJPEG = Data([0xff, 0xd8, 0xff]) + Data(repeating: 0, count: ExactWindowStill.maxJPEGBytes - 3)
    var accepted = 0
    for (n, row) in rows.enumerated() {
        // Past the rate for every write, so only the shared total can refuse one.
        let at = now + .milliseconds(260 * (n + 1))
        precondition(budget.requestStill(offer: budgetOffer, generation: budgetList.generation, choice: row.id,
                                         viewer: a, at: 4, foreground: true))
        precondition(budget.nextStill(offer: budgetOffer, generation: budgetList.generation, viewer: a, at: 4,
                                      foreground: true, now: at) == row.id)
        budget.writeStill(maxJPEG, choice: row.id, to: a, at: 4, revoked: false, foreground: true, pendingBytes: 0,
                          now: at) { _ in accepted += 1 }
    }
    precondition(accepted == 15)
    // A still asked first does not cost the list its icons: the same viewer joins the one queue, once.
    precondition(budget.requestIcons(offer: budgetOffer, generation: budgetList.generation, viewer: a,
                                     at: 4, foreground: true) == rows)
    precondition(budget.requestIcons(offer: budgetOffer, generation: budgetList.generation, viewer: a,
                                     at: 4, foreground: true) == nil)
    precondition(budget.requestIcons(offer: budgetOffer, generation: budgetList.generation, viewer: b,
                                     at: 4, foreground: true) == nil)
    print("Exact-window stills: one ask per drawn row, the icon gate, shared rate and total, JPEG only, ended by a choose.")
}

/// A request answered with the list at once: `lookup`, then the catalog fills it. No approval anywhere.
func ready(_ session: ObjectIdentifier, _ key: Data, at now: TimeInterval,
           sources: [WindowPickerBroker.Source] = [one, two]) -> WindowPickerState {
    guard case .lookup(let lookup) = broker.request(from: session, key: key, now: now) else { fatalError("no lookup at \(now)") }
    precondition(broker.state(for: session, key: key) == .init(state: .pending))
    precondition(broker.fill(lookup, sources: sources, now: now) == session)
    return broker.state(for: session, key: key)
}
func grant(_ outcome: WindowPickerBroker.ChooseOutcome) -> (WindowPickerBroker.Source, WindowPickerBroker.Ticket)? {
    if case .grant(let s, let t) = outcome { return (s, t) }
    return nil
}

// Gate: only a paired, pinned, unlocked, unrevoked session of Sill.app's one-window host is offered choice at all,
// so an unknown, unpaired, revoked or locked session never gets a list (no request of its is ever answered).
func gate(policy: Bool = true, unlocked: Bool = true, revoked: Bool = false, key: Data? = keyA, paired: Bool = true,
          other: Bool = false, manual: Bool = false, reserved: Bool = false) -> Bool {
    WindowPickerGate.offers(scopedMode: true, policy: policy, unlocked: unlocked, shuttingDown: false, revoked: revoked,
                            key: key, paired: paired, otherRecipientLive: other, manualGrant: manual, reservedByOther: reserved)
}
precondition(gate())
precondition(!gate(key: nil) && !gate(paired: false) && !gate(revoked: true) && !gate(unlocked: false))
precondition(!gate(policy: false) && !gate(other: true) && !gate(manual: true) && !gate(reserved: true))
precondition(!WindowPickerGate.offers(scopedMode: false, policy: true, unlocked: true, shuttingDown: false, revoked: false,
                                      key: keyA, paired: true, otherRecipientLive: false, manualGrant: false,
                                      reservedByOther: false))
// A second device's hello while another holds the one share (or its pick) is refused with a reason;
// a device that may stay, an independent Terminal consent link, and a Mirror owner (which still
// offers Mirror, and may hand it over) are not.
precondition(WindowPickerGate.refusesHello(singleWindow: true, terminalConsent: false,
                                           ownerElsewhere: true, ownerIsMirror: false, shareElsewhere: false))
precondition(WindowPickerGate.refusesHello(singleWindow: true, terminalConsent: false,
                                           ownerElsewhere: false, ownerIsMirror: false, shareElsewhere: true))
precondition(!WindowPickerGate.refusesHello(singleWindow: true, terminalConsent: false,
                                            ownerElsewhere: false, ownerIsMirror: false, shareElsewhere: false))
precondition(!WindowPickerGate.refusesHello(singleWindow: true, terminalConsent: false,
                                            ownerElsewhere: true, ownerIsMirror: true, shareElsewhere: false))
precondition(WindowPickerGate.refusesHello(singleWindow: true, terminalConsent: false,
                                           ownerElsewhere: true, ownerIsMirror: true, shareElsewhere: true))
precondition(!WindowPickerGate.refusesHello(singleWindow: false, terminalConsent: false,
                                            ownerElsewhere: true, ownerIsMirror: false, shareElsewhere: true))
precondition(!WindowPickerGate.refusesHello(singleWindow: true, terminalConsent: true,
                                            ownerElsewhere: true, ownerIsMirror: false, shareElsewhere: true))

// No per-choice confirmation: a trusted request is a lookup at once, and its fill is the list. No sheet, no answer.
precondition(broker.state(for: a, key: keyA).state == .available)
let modeRequest = ViewerModeRequest(generation: UUID().uuidString.lowercased(), mode: .mirror)
precondition(ViewerModeRequest.parse(Wire.encode(modeRequest)) == modeRequest)
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: "stale", mode: .mirror))) == nil)
let exactDisplay = UUID().uuidString.lowercased()
let controlRequest = ViewerModeRequest(generation: modeRequest.generation, mode: .mirror, display: exactDisplay, control: true)
precondition(ViewerModeRequest.parse(Wire.encode(controlRequest)) == controlRequest)
let wrongMode = ViewerModeRequest(generation: modeRequest.generation, mode: .windows, display: exactDisplay, control: true)
precondition(ViewerModeRequest.parse(Wire.encode(wrongMode)) == nil)
// autoFPS rides beside the ordinary fields, and only there: the marked flat requests keep their exact shapes.
let autoRequest = ViewerModeRequest(generation: modeRequest.generation, mode: .mirror, display: exactDisplay,
                                    control: true, autoFPS: true)
precondition(ViewerModeRequest.parse(Wire.encode(autoRequest)) == autoRequest)
precondition(String(decoding: Wire.encode(autoRequest), as: UTF8.self).contains("\"autoFPS\":true"),
             "autoFPS is the key's spelling")
let autoJSON = #"{"generation":"\#(modeRequest.generation)","mode":"mirror","display":"\#(exactDisplay)","control":true"#
precondition(ViewerModeRequest.parse(Data((autoJSON + "}").utf8))?.autoFPS == nil,
             "an older device's request has no autoFPS: nil")
precondition(ViewerModeRequest.parse(Data((autoJSON + #","autoFPS":false}"#).utf8))?.autoFPS == false,
             "an explicit false stays false, not nil (the legacy rule)")
precondition(ViewerModeRequest.parse(Data((autoJSON + #","autoFPS":1}"#).utf8)) == nil,
             "autoFPS is a JSON bool: 1 refuses the whole request")
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: modeRequest.generation, mode: .windows,
                                                                   autoFPS: true, singleWindow: 1))) == nil,
             "the exact single-window request keeps its three keys: autoFPS is never attached")
struct ViewerModeRequestBeforeAutoFPS: Decodable { let generation: String; let mode: ViewerMode; let display: String?; let control: Bool? }
precondition((try? JSONDecoder().decode(ViewerModeRequestBeforeAutoFPS.self, from: Wire.encode(autoRequest)))?.control == true,
             "an older host's request reader ignores autoFPS")
var mirrorList = WindowList(macName: "Mac", windows: [], active: .desktop)
mirrorList.scopedWindow = true
mirrorList.viewerModes = ViewerModeState(generation: modeRequest.generation, offered: [.mirror], active: .mirror)
precondition(ViewerModeState.mirrorPictureScope(in: mirrorList, paired: true) == modeRequest.generation)
let pictureScope = UUID().uuidString.lowercased()
let controlScope = UUID().uuidString.lowercased()
let display = ViewerMirrorState.Display(id: exactDisplay, name: "Display")
mirrorList.viewerModes = ViewerModeState(generation: UUID().uuidString.lowercased(), offered: [.mirror], active: .mirror,
    mirror: .init(displays: [display], display: exactDisplay, canControl: true, pictureScope: pictureScope))
precondition(ViewerModeState.mirrorPictureScope(in: mirrorList, paired: true) == pictureScope)
mirrorList.viewerModes = ViewerModeState(generation: UUID().uuidString.lowercased(), offered: [.mirror], active: .mirror,
    mirror: .init(displays: [display], display: exactDisplay, canControl: true, controlScope: controlScope, pictureScope: pictureScope))
precondition(ViewerModeState.mirrorPictureScope(in: mirrorList, paired: true) == pictureScope)
precondition(ViewerModeState.mirrorPictureScope(in: mirrorList, paired: false) == nil)
let firstInput = mirrorList.viewerModes?.mirrorInputPicture
let newSpace = ViewerMirrorState.Spaces(revision: UUID().uuidString.lowercased(), current: "2", ids: ["1", "2"])
mirrorList.viewerModes = ViewerModeState(generation: modeRequest.generation, offered: [.mirror], active: .mirror,
    mirror: .init(displays: [display], display: exactDisplay, canControl: true, controlScope: controlScope,
                  spaces: newSpace, pictureScope: pictureScope))
precondition(firstInput?.control == controlScope && mirrorList.viewerModes?.mirrorInputPicture?.space == "2")
precondition(firstInput != mirrorList.viewerModes?.mirrorInputPicture)
precondition(ViewerModeState.mirrorPictureScope(in: mirrorList, paired: true) == pictureScope)
mirrorList.viewerModes = ViewerModeState(generation: modeRequest.generation, offered: [.mirror], active: .mirror,
    mirror: .init(displays: [display], display: exactDisplay, canControl: true, controlScope: controlScope,
                  spaces: newSpace, inputPaused: true, pictureScope: pictureScope))
precondition(mirrorList.viewerModes?.mirrorInputPicture == nil)
mirrorList.locked = true
precondition(ViewerModeState.mirrorPictureScope(in: mirrorList, paired: true) == nil)
let first = ready(a, keyA, at: 0)
precondition(first.state == .ready && first.choices?.count == 2 && first.version == 1 && first.page == 0 && first.pageCount == 1)
precondition(WindowPickerMessage.isLowercaseUUID(first.offer!))
precondition(first.choices!.allSatisfy { WindowPickerMessage.isLowercaseUUID($0.id) && $0.id != "11" && $0.kind == "window" })
precondition(first.choices![1].app.unicodeScalars.count == WindowPickerState.maxApp && !first.choices![1].title.contains("\u{7}"))
precondition(first.choices![0].appID != first.choices![1].appID && first.choices![0].detail == nil)
precondition(broker.state(for: b, key: keyB).state == .available)          // never another client's list
precondition(broker.state(for: a, key: keyB).state == .available)          // never another key on that id
precondition(broker.liveOffers == [a: UUID(uuidString: first.offer!)!])
// Running App images identify one exact on-screen choice per app and only its own live offer.
let previewOffer = UUID(uuidString: first.offer!)!
let previews = broker.previewSources(for: a, key: keyA, offerID: previewOffer, now: 0)
precondition(previews.map(\.source.windowID) == [one.windowID, two.windowID])
precondition(broker.previewSources(for: b, key: keyB, offerID: previewOffer, now: 0).isEmpty)
precondition(broker.previewSources(for: a, key: keyB, offerID: previewOffer, now: 0).isEmpty)
precondition(broker.previewSources(for: a, key: keyA, offerID: previewOffer, now: 120).isEmpty)
// A Mirror focus preserves the ready offer and resolves its exact disclosed window.
let focusChoice = first.choices![0].id
precondition(broker.mirrorFocusSource(offer: first.offer!, choice: focusChoice, for: a, key: keyA, now: 0) == one)
precondition(broker.state(for: a, key: keyA).offer == first.offer)
let focusGesture = TrackpadGesture(gesture: TrackpadGesture.focusMirrorWindow,
                                   pickerOffer: first.offer, pickerChoice: focusChoice)
precondition(Wire.decode(TrackpadGesture.self, from: Wire.encode(focusGesture)) == focusGesture)
let focusCapability = WindowPickerState(state: .available, mirrorFocus: WindowPickerState.mirrorFocusVersion)
precondition(Wire.decode(WindowPickerState.self, from: Wire.encode(focusCapability)) == focusCapability)
var focusableChoice = first.choices![0]
focusableChoice.mirrorFocusable = true
precondition(Wire.decode(WindowPickerState.Choice.self, from: Wire.encode(focusableChoice))?.mirrorFocusable == true)
focusableChoice.mirrorFocusable = false
precondition(Wire.decode(WindowPickerState.Choice.self, from: Wire.encode(focusableChoice))?.mirrorFocusable == false)
precondition(Wire.decode(WindowPickerState.Choice.self, from: Wire.encode(first.choices![0]))?.mirrorFocusable == nil)
// A different connection, pairing, expired offer or guessed choice never resolves a window.
precondition(broker.mirrorFocusSource(offer: first.offer!, choice: focusChoice, for: b, key: keyA, now: 0) == nil)
precondition(broker.mirrorFocusSource(offer: first.offer!, choice: focusChoice, for: a, key: keyB, now: 0) == nil)
precondition(broker.mirrorFocusSource(offer: first.offer!, choice: focusChoice, for: a, key: keyA, now: 120) == nil)
precondition(broker.mirrorFocusSource(offer: first.offer!, choice: UUID().uuidString.lowercased(), for: a, key: keyA, now: 0) == nil)
precondition(broker.mirrorFocusSource(offer: "invalid", choice: focusChoice, for: a, key: keyA, now: 0) == nil)
let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
let previewPacket = PickerPreview.encode(offer: previewOffer, choice: previews[0].id, jpeg: jpeg)!
let decodedPreview = PickerPreview.decode(previewPacket)!
precondition(decodedPreview.offer == first.offer && decodedPreview.choice == first.choices?[0].id && decodedPreview.jpeg == jpeg)
precondition(PickerPreview.decode(previewPacket.prefix(72)) == nil)
precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .request, previews: true)))?.previews == true)
precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .request, allApps: true, previews: true))) == nil)
precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .cancelPreviews)))?.action == .cancelPreviews)
precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .cancelPreviews, offer: first.offer))) == nil)
let windowPreviewRequest = WindowPickerMessage(action: .request, previews: true, windowPreviews: true)
precondition(WindowPickerMessage.parse(Wire.encode(windowPreviewRequest)) == windowPreviewRequest)
precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .request, windowPreviews: true))) == nil)
precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .request, offer: first.offer,
                                                                       previews: true, windowPreviews: true))) == nil)
precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .request, allApps: true,
                                                                       previews: true, windowPreviews: true))) == nil)

do {
    let duplicateTitle = "Synthetic draft"
    let sameInstance = [UInt32(701), 702].map {
        WindowPickerBroker.Source(windowID: $0, pid: 11, launched: date, app: "Studio", title: duplicateTitle, bundleID: "x.studio")
    }
    let another = WindowPickerBroker.Source(windowID: 703, pid: 22, launched: date, app: "Studio",
                                             title: duplicateTitle, bundleID: "x.studio")
    let minimized = WindowPickerBroker.Source(windowID: 704, pid: 22, launched: date, app: "Studio",
                                               title: duplicateTitle, bundleID: "x.studio", kind: .minimized)
    let offscreen = WindowPickerBroker.Source(windowID: 705, pid: 11, launched: date, app: "Studio",
                                               title: duplicateTitle, bundleID: "x.studio", kind: .offscreen)
    let closed = WindowPickerBroker.Source(windowID: 0, pid: 0, launched: date, app: "Studio", title: "",
                                            bundleID: "x.closed", kind: .closedApp(bundlePath: "/synthetic/Closed.app"))
    let arranged = WindowPickerCatalog.arrange([closed] + sameInstance + [another, minimized, offscreen])
    precondition(arranged.filter { $0.kind == .window }.map(\.app) == ["Studio", "Studio", "Studio (2)"])
    precondition(arranged.filter { $0.kind == .window }.map(\.label) == [duplicateTitle, "\(duplicateTitle) · 2", duplicateTitle])
    var fixture = WindowPickerBroker()
    guard case .lookup(let lookup) = fixture.request(from: a, key: keyA, now: 1) else { fatalError("fixture lookup") }
    precondition(fixture.fill(lookup, sources: arranged, now: 1) == a)
    let listed = fixture.state(for: a, key: keyA)
    let exactOffer = UUID(uuidString: listed.offer!)!
    let exact = fixture.previewSources(for: a, key: keyA, offerID: exactOffer, now: 2, perWindow: true)
    precondition(exact.map(\.source.windowID) == [701, 702, 703])
    precondition(exact.map(\.source.pid) == [11, 11, 22])
    precondition(Set(exact.map(\.id)).count == 3)
    let extendedRequest = WindowPickerMessage(action: .request, previews: true, windowPreviews: true, offscreenPreviews: true)
    precondition(WindowPickerMessage.parse(Wire.encode(extendedRequest)) == extendedRequest)
    precondition(WindowPickerMessage.parse(Wire.encode(WindowPickerMessage(action: .request, previews: true,
                                                                           offscreenPreviews: true))) == nil)
    let extended = fixture.previewSources(for: a, key: keyA, offerID: exactOffer, now: 2,
                                          perWindow: true, offscreen: true)
    precondition(extended.map(\.source.windowID) == [701, 702, 703, 705, 704])
    precondition(listed.choices?.filter { $0.permitsPreview(offscreen: true) }.count == 5)
    precondition(listed.choices?.filter { $0.permitsPreview(offscreen: false) }.count == 3)
    precondition(fixture.request(from: a, key: keyA, offer: listed.offer, query: duplicateTitle, now: 2) == .paged)
    precondition(fixture.state(for: a, key: keyA).choices?.compactMap(\.id) == listed.choices?.compactMap(\.id))
    for target in extended {
        let focus = fixture.mirrorFocusSource(offer: listed.offer!, choice: target.id.uuidString.lowercased(),
                                              for: a, key: keyA, now: 2)
        precondition(focus == target.source)
        var choiceFixture = fixture
        let picked = grant(choiceFixture.choose(offer: listed.offer!, id: target.id.uuidString.lowercased(),
                                                 from: a, key: keyA, now: 2))?.0
        precondition(picked == target.source)
        precondition(choiceFixture.previewSources(for: a, key: keyA, offerID: exactOffer, now: 2, perWindow: true).isEmpty)
    }
    var revoked = fixture
    revoked.forget(a)
    fixture.cancelAll(now: 2)
    precondition([revoked, fixture].allSatisfy {
        $0.previewSources(for: a, key: keyA, offerID: exactOffer, now: 2, perWindow: true).isEmpty
    })
}
// A list is not a choice under way, and another device may list at the same time.
precondition(!broker.inProgress && !broker.reserved(against: keyB))
let otherList = ready(b, keyB, at: 0)
precondition(otherList.state == .ready && otherList.offer != first.offer)
broker.forget(b)
// Spacing: a fresh list again right away is ignored; after it, a fresh offer replaces the old one.
precondition(broker.request(from: a, key: keyA, now: 0.5) == .ignored)
let again = ready(a, keyA, at: 2)
precondition(again.offer != first.offer && broker.liveOffers == [a: UUID(uuidString: again.offer!)!])

// Paging: a request naming the live offer pages the same snapshot (ids valid on every page); others refresh.
let many = (0..<130).map {
    WindowPickerBroker.Source(windowID: UInt32(100 + $0), pid: 9, launched: date, app: "Big", title: "W\($0)", bundleID: "x.big")
}
let page0 = ready(a, keyA, at: 10, sources: many)
precondition(page0.pageCount == 3 && page0.page == 0 && page0.choices?.count == WindowPickerState.maxChoices)
precondition(Set(page0.choices!.compactMap(\.appID)).count == 1)                     // one instance, one appID
precondition(broker.request(from: a, key: keyA, page: 2, offer: page0.offer, now: 10.1) == .paged)
let page2 = broker.state(for: a, key: keyA)
precondition(page2.offer == page0.offer && page2.page == 2 && page2.choices?.count == 130 - 96)
precondition(page2.choices![0].title == "W96" && page2.choices![0].appID == page0.choices![0].appID)
let multiPagePreviews = broker.previewSources(for: a, key: keyA, offerID: UUID(uuidString: page0.offer!)!, now: 10.1)
precondition(multiPagePreviews.map(\.source) == [many[0]]) // one representative across every page
let allPagePreviews = broker.previewSources(for: a, key: keyA, offerID: UUID(uuidString: page0.offer!)!,
                                            now: 10.1, perWindow: true)
precondition(allPagePreviews.map(\.source) == many)
precondition(allPagePreviews[97].id.uuidString.lowercased() == page2.choices![1].id)
precondition(broker.request(from: a, key: keyA, page: 9, offer: page0.offer, now: 10.2) == .paged)
precondition(broker.state(for: a, key: keyA).page == 2)                               // clamped
precondition(broker.request(from: b, key: keyB, page: 1, offer: page0.offer, now: 10.2) != .paged)   // not b's offer
broker.forget(b)
let late = grant(broker.choose(offer: page0.offer!, id: page2.choices![1].id, from: a, key: keyA, now: 11))!
precondition(late.0 == many[97] && broker.isCurrent(late.1))                          // a later page's id picks exactly
broker.finish(late.1)
let capped = (0..<600).map {
    WindowPickerBroker.Source(windowID: UInt32(1000 + $0), pid: 9, launched: date, app: "Big", title: "W\($0)", bundleID: "x.big")
}
let capState = ready(a, keyA, at: 20, sources: capped)
precondition(capState.pageCount == WindowPickerState.maxPages)
_ = broker.request(from: a, key: keyA, page: 50, offer: capState.offer, now: 20.1)
precondition(broker.state(for: a, key: keyA).page == WindowPickerState.maxPages - 1)
broker.forget(a)

// Choose: another session or key is ignored; a wrong id is refused, consumes the offer and is terminal (denied).
let third = ready(a2, keyA, at: 30)
let offer = third.offer!, pick = third.choices![0].id
precondition(broker.choose(offer: offer, id: pick, from: b, key: keyB, now: 31) == .ignored)
precondition(broker.choose(offer: offer, id: pick, from: a2, key: keyB, now: 31) == .ignored)
precondition(broker.choose(offer: offer, id: UUID().uuidString.lowercased(), from: a2, key: keyA, now: 31) == .refused)
precondition(broker.state(for: a2, key: keyA).state == .denied && broker.liveOffers.isEmpty)
precondition(broker.choose(offer: offer, id: pick, from: a2, key: keyA, now: 31) == .ignored)   // consumed
// Cooldown follows the key across a reconnect, then lapses.
precondition(broker.request(from: a, key: keyA, now: 32) == .ignored)
precondition(broker.state(for: a, key: keyA).state == .denied)

// A good choose grants exactly the one matched source under a ticket, at once: no Mac step in between.
let fourth = ready(a2, keyA, at: 40)
guard let (picked, ticket) = grant(broker.choose(offer: fourth.offer!, id: fourth.choices![1].id,
                                                  from: a2, key: keyA, now: 41)) else { fatalError("no grant") }
precondition(picked == two && ticket.key == keyA && broker.isCurrent(ticket) && broker.inProgress)
precondition(broker.reserved(against: keyB) && broker.request(from: b, key: keyB, now: 50) == .ignored)
precondition(broker.state(for: a2, key: keyA).state == .available)        // in flight: not an answer yet
broker.finish(ticket)
precondition(!broker.isCurrent(ticket) && !broker.inProgress && !broker.fail(ticket, now: 42))

// A valid choose whose grant fails (an app with no window to share) is denied with its note.
let fifth = ready(a2, keyA, at: 60)
let t5 = grant(broker.choose(offer: fifth.offer!, id: fifth.choices![0].id, from: a2, key: keyA, now: 61))!.1
precondition(broker.fail(t5, note: "Notes has no window that can be shared.", now: 62))
let failed = broker.state(for: a2, key: keyA)
precondition(failed.state == .denied && failed.note == "Notes has no window that can be shared." && failed.choices == nil)

// Stop at the Mac (and lock, sleep, quit, a manual grant): every list, pick and handoff is voided; nothing resumes.
let sixth = ready(b, keyB, at: 100)
let listed = ready(a, keyA, at: 100)
let t6 = grant(broker.choose(offer: sixth.offer!, id: sixth.choices![0].id, from: b, key: keyB, now: 101))!.1
broker.cancelAll(now: 102)
precondition(!broker.isCurrent(t6) && !broker.fail(t6, now: 103) && broker.state(for: b, key: keyB).state == .denied)
precondition(broker.liveOffers.isEmpty && broker.choose(offer: listed.offer!, id: listed.choices![0].id, from: a, key: keyA,
                                                         now: 103) == .ignored)
broker.finish(t6)                                                          // a late success publishes nothing new
precondition(!broker.inProgress && broker.state(for: a, key: keyA).state == .available)
// A lookup under way when Stop came is gone: its fill lists nothing.
guard case .lookup(let stopped) = broker.request(from: a, key: keyA, now: 110) else { fatalError() }
broker.cancelAll(now: 110)
precondition(broker.fill(stopped, sources: [one], now: 110) == nil && broker.liveOffers.isEmpty)

// Revocation of a key (pairing removed, route cut) ends its lookup, list, pick and handoff, with no session at all.
guard case .lookup(let revokedLookup) = broker.request(from: a, key: keyA, now: 200) else { fatalError() }
broker.revoke(key: keyA)
precondition(broker.fill(revokedLookup, sources: [one], now: 200) == nil && broker.state(for: a, key: keyA).state == .available)
let seventh = ready(a, keyA, at: 210)
let t7 = grant(broker.choose(offer: seventh.offer!, id: seventh.choices![0].id, from: a, key: keyA, now: 211))!.1
precondition(broker.hold(t7, source: one, route: home, now: 212))
broker.forget(a)
precondition(broker.handoffKey == keyA && broker.keys == [keyA])
broker.revoke(key: keyA)
precondition(broker.handoffKey == nil && broker.takeHandoff(for: keyA, route: home, now: 213) == nil)

// Expiry: an offer lapses; a lookup that hung ends quietly; a denial stops showing.
let stale = ready(a, keyA, at: 300)
precondition(broker.expire(now: 300 + WindowPickerBroker.offerLifetime))
var lapsedBroker = broker
_ = lapsedBroker.expire(now: 300 + WindowPickerBroker.offerLifetime + WindowPickerBroker.deniedShown)
precondition(lapsedBroker.choose(offer: stale.offer!, id: stale.choices![0].id, from: a, key: keyA, now: 481) == .ignored)
precondition(broker.state(for: a, key: keyA).state == .available && broker.liveOffers[a] == nil)
precondition(broker.choose(offer: stale.offer!, id: stale.choices![0].id, from: b, key: keyB, now: 421) == .ignored)
precondition(broker.choose(offer: stale.offer!, id: stale.choices![0].id, from: a, key: keyA, now: 421) == .refused)
precondition(broker.state(for: a, key: keyA).note == "The app list expired. Open Choose App and try again.")
precondition(broker.choose(offer: stale.offer!, id: stale.choices![0].id, from: a, key: keyA, now: 421) == .ignored)
guard case .lookup(let delayed) = broker.request(from: b, key: keyB, now: 500) else { fatalError() }
let deadline = 500 + WindowPickerBroker.lookupTimeout
precondition(broker.isLookingUp(delayed, for: b, key: keyB, now: deadline - 1))
precondition(broker.fill(delayed, sources: [one], now: deadline) == nil && broker.liveOffers.isEmpty)
precondition(broker.expire(now: deadline) && broker.state(for: b, key: keyB).state == .available)
_ = broker.expire(now: 10_000)
precondition(broker.isIdle)

// A pick that never finishes frees the slot (denied).
let eighth = ready(a, keyA, at: 11_000)
let t8 = grant(broker.choose(offer: eighth.offer!, id: eighth.choices![0].id, from: a, key: keyA, now: 11_001))!.1
precondition(WindowPickerBroker.pickLifetime == 20)
precondition(broker.canPublish(t8, now: 11_020) && !broker.canPublish(t8, now: 11_021))
precondition(!broker.hold(t8, source: one, route: home, now: 11_021))
_ = broker.expire(now: 11_001 + WindowPickerBroker.pickLifetime)
precondition(!broker.isCurrent(t8) && broker.state(for: a, key: keyA).state == .denied && !broker.inProgress)

// Bounded tables: many keys' denials keep at most maxKeys; the oldest goes first.
for i in 0..<(WindowPickerBroker.maxKeys + 10) {
    let key = Data([9, UInt8(i)])
    let s = ready(a, key, at: 20_000 + Double(i) * 10, sources: [one])
    let t = grant(broker.choose(offer: s.offer!, id: s.choices![0].id, from: a, key: key, now: 20_001 + Double(i) * 10))!.1
    precondition(broker.fail(t, now: 20_002 + Double(i) * 10))
}
precondition(broker.state(for: a, key: Data([9, 0])).state == .available)
precondition(broker.state(for: a, key: Data([9, UInt8(WindowPickerBroker.maxKeys + 9)])).state == .denied)
_ = broker.expire(now: 1_000_000)
precondition(broker.isIdle)

// Handoff: one claim of the exact source, same key and same route only, within its lifetime, as a new pick.
func held(at now: TimeInterval, revealedWindow: WindowInfo? = nil) {
    let s = ready(a, keyA, at: now)
    let t = grant(broker.choose(offer: s.offer!, id: s.choices![0].id, from: a, key: keyA, now: now))!.1
    precondition(broker.deadline(for: t) == now + WindowPickerBroker.pickLifetime)
    if var wrong = revealedWindow {
        wrong.id += 1
        precondition(!broker.hold(t, source: one, route: home, now: now, revealedWindow: wrong))
    }
    precondition(broker.hold(t, source: one, route: home, now: now, revealedWindow: revealedWindow))
    precondition(broker.state(for: a2, key: keyA).state == .available)        // owned handoff: not terminal
    precondition(broker.reserved(against: keyB))
}
let revealed = WindowInfo(id: one.windowID, title: one.title, appName: one.app, bundleID: one.bundleID,
                          width: 640, height: 480)
held(at: 2_000_000, revealedWindow: revealed)
precondition(broker.takeHandoff(for: keyB, route: home, now: 2_000_001) == nil)
let claimed = broker.takeHandoff(for: keyA, route: home, now: 2_000_001)!
precondition(!broker.canPublish(claimed.1, now: 2_000_000 + WindowPickerBroker.pickLifetime))
precondition(claimed.source == one && broker.isCurrent(claimed.ticket) && claimed.revealedWindow == revealed)
precondition(broker.takeHandoff(for: keyA, route: home, now: 2_000_001) == nil)
broker.finish(claimed.1)
held(at: 2_000_100)
precondition(broker.takeHandoff(for: keyA, route: away, now: 2_000_101) == nil)   // another route: voided
precondition(broker.state(for: a2, key: keyA).state == .denied && broker.handoffKey == nil)
_ = broker.expire(now: 3_000_000)
held(at: 3_000_100)
precondition(broker.takeHandoff(for: keyA, route: home, now: 3_000_100 + WindowPickerBroker.handoffLifetime) == nil)
held(at: 3_100_000)
broker.cancelAll(now: 3_100_001)
precondition(broker.takeHandoff(for: keyA, route: home, now: 3_100_001) == nil)
// A voided pick cannot become a handoff.
let s9 = ready(a, keyA, at: 4_000_000)
let t9 = grant(broker.choose(offer: s9.offer!, id: s9.choices![0].id, from: a, key: keyA, now: 4_000_000))!.1
broker.cancelAll(now: 4_000_001)
precondition(!broker.hold(t9, source: one, route: home, now: 4_000_001) && broker.handoffKey == nil)
_ = broker.expire(now: 5_000_000)

// Catalog order and labels: apps with a window on screen first, then minimized-only, then app-only choices;
// instances grouped by process and launch, a shared name numbered, a repeated title numbered, app rows labelled.
let safariLaunch = WindowOwnerLaunch.kernel(seconds: 2, microseconds: 100)
let laterSafariLaunch = WindowOwnerLaunch.kernel(seconds: 2, microseconds: 101)
let arranged = WindowPickerCatalog.arrange([
    .init(windowID: 0, pid: 30, launched: date, app: "Zed", title: "", bundleID: "x.z", kind: .app(hidden: true)),
    .init(windowID: 21, pid: 20, launched: safariLaunch, app: "Safari", title: "Docs", bundleID: "x.s"),
    .init(windowID: 0, pid: 31, launched: .kernel(seconds: 2, microseconds: 0), app: "Finder", title: "", bundleID: "x.f", kind: .app(hidden: false)),
    .init(windowID: 41, pid: 40, launched: date, app: "Notes", title: "Draft", bundleID: "x.n", kind: .minimized),
    .init(windowID: 22, pid: 20, launched: safariLaunch, app: "Safari", title: "Docs", bundleID: "x.s"),
    .init(windowID: 51, pid: 20, launched: laterSafariLaunch, app: "Safari", title: "Other", bundleID: "x.s"),
    .init(windowID: 23, pid: 20, launched: safariLaunch, app: "Safari", title: "Mail", bundleID: "x.s", kind: .minimized),
    .init(windowID: 61, pid: 60, launched: date, app: "Code", title: "", bundleID: "x.c"),
])
precondition(arranged.map(\.windowID) == [61, 21, 22, 23, 51, 41, 0, 0] && arranged.map(\.pid).suffix(2) == [31, 30])
precondition(arranged.map(\.app) == ["Code", "Safari", "Safari", "Safari", "Safari (2)", "Notes", "Finder", "Zed"])
precondition(arranged.map(\.label) == ["Untitled window", "Docs", "Docs · 2", "Mail", "Other", "Draft", "", "Hidden app"])
precondition(arranged[1].title == "Docs" && arranged[2].title == "Docs")    // the grant still checks the exact title
let rows = ready(a, keyA, at: 6_000_000, sources: arranged).choices!
precondition(rows.map(\.kind) == ["window", "window", "window", "window", "window", "window", "app", "app"])
precondition(rows.map(\.detail) == [nil, nil, nil, "Minimized", nil, "Minimized", nil, "Hidden"])
precondition(rows[6].title.isEmpty && rows[6].app == "Finder")
precondition(rows[1].appID == rows[3].appID && rows[3].appID != rows[4].appID && rows[0].appID != rows[1].appID)
broker.forget(a)
_ = broker.expire(now: 7_000_000)

// Stop while a grant awaits: the grant judges its ticket after each await and publishes nothing.
@MainActor final class Host {
    var broker = WindowPickerBroker()
    let publication = ScopedPublication()
    var gate: CheckedContinuation<Void, Never>?
    var done = false
    var now: TimeInterval = 0
    let recipient = ObjectIdentifier(NSObject.self)
    /// Mirrors StreamCoordinator.grantPicked: an await (the reveal, the window lookup, the capture's start), then
    /// the ticket judged, then prepare and activate (the publication).
    func grantPicked(_ ticket: WindowPickerBroker.Ticket, awaits: Int) async -> Bool {
        defer { done = true }
        let wanted = { self.broker.canPublish(ticket, now: self.now) }
        let generation = UUID()
        for step in 0..<awaits {
            await withCheckedContinuation { gate = $0 }
            guard wanted() else { _ = broker.fail(ticket, now: 1); return false }
            if step == 0 { publication.prepare(.init(generation: generation, recipient: recipient, clipboard: false, microphone: false)) }
        }
        guard wanted(), publication.activate(generation) else { _ = broker.fail(ticket, now: 1); return false }
        broker.finish(ticket)
        return true
    }
    func step() async {
        while gate == nil && !done { await Task.yield() }
        if let g = gate { gate = nil; g.resume() }
    }
    func stop() { broker.cancelAll(now: 1); publication.revokeCurrent() }
    func pick() -> WindowPickerBroker.Ticket {
        guard case .lookup(let q) = broker.request(from: a, key: keyA, now: 0) else { fatalError() }
        _ = broker.fill(q, sources: [one], now: 0)
        let s = broker.state(for: a, key: keyA)
        return grant(broker.choose(offer: s.offer!, id: s.choices![0].id, from: a, key: keyA, now: 0))!.1
    }
}
@MainActor func pendingStop(stopAfter: Int, awaits: Int) async {
    let host = Host()
    let t = host.pick()
    let run = Task { @MainActor in await host.grantPicked(t, awaits: awaits) }
    for _ in 0..<stopAfter { await host.step() }
    host.stop()                                  // Stop at the Mac (no active share yet when stopAfter is 0)
    for _ in stopAfter..<awaits { await host.step() }
    let granted = await run.value
    precondition(!granted && host.publication.grant == nil, "Stop after \(stopAfter) awaits still published")
    precondition(host.broker.state(for: a, key: keyA).state == .denied && !host.broker.inProgress)
}
@MainActor func pendingUntouched() async {
    let host = Host()
    let t = host.pick()
    let run = Task { @MainActor in await host.grantPicked(t, awaits: 3) }
    for _ in 0..<3 { await host.step() }
    let granted = await run.value
    precondition(granted && host.publication.grant != nil && !host.broker.inProgress)
}
for after in 0..<3 { await pendingStop(stopAfter: after, awaits: 3) }
await pendingUntouched()

// The clock expires while capture is starting. The waiting recipient can receive the failure
// before the framework returns, and resuming it later cannot activate the prepared grant.
@MainActor func timeoutDuringPreparation() async {
    let host = Host()
    let ticket = host.pick()
    let run = Task { @MainActor in await host.grantPicked(ticket, awaits: 2) }
    await host.step()
    while host.gate == nil { await Task.yield() }
    host.now = WindowPickerBroker.pickLifetime
    precondition(host.broker.expire(now: host.now))
    let waiting = host.broker.state(for: a, key: keyA)
    precondition(waiting.state == .denied && waiting.note == "The Mac took too long to open this app. Choose it again to retry.")
    precondition(host.publication.grant == nil && host.publication.admitsWaitingList(
        offer: nil, to: a, sameConnection: true, revoked: false, locked: false))
    await host.step()
    let granted = await run.value
    precondition(!granted && host.publication.grant == nil)
}
await timeoutDuringPreparation()

// Privacy-safe labels: at most 128 / 256 code points, controls, separators and bidi overrides stripped,
// legitimate Unicode (right-to-left text, combining marks, emoji sequences) kept whole.
let family = "👨‍👩‍👧"                                       // 5 code points, one character
let tricky = "a\u{202E}txt.exe\u{2066}b\u{2069}\u{2028}c\u{200F}"
let label = WindowPickerState.Choice.bounded(id: UUID(), app: "\u{202D}App\u{0}", title: tricky)
precondition(label.app == "App")
precondition(label.title == "atxt.exebc\u{200F}")
let arabic = "ملاحظات" + "é" + "\u{0301}"
precondition(WindowPickerState.Choice.bounded(id: UUID(), app: arabic, title: family).title == family)
precondition(WindowPickerState.Choice.bounded(id: UUID(), app: arabic, title: "").app == arabic)
let long = WindowPickerState.Choice.bounded(id: UUID(), app: String(repeating: family, count: 40),
                                            title: String(repeating: "e\u{0301}", count: 300))
precondition(long.app.unicodeScalars.count <= WindowPickerState.maxApp && long.app.hasSuffix("…"))
precondition(long.app.dropLast().allSatisfy { $0 == Character(family) })        // never a broken family
precondition(long.title.unicodeScalars.count <= WindowPickerState.maxTitle && long.title.hasSuffix("…"))
precondition(long.title.dropLast().allSatisfy { $0 == Character("e\u{0301}") })
precondition(WindowPickerState.Choice.bounded(id: UUID(), app: "x", title: String(repeating: "y", count: 256)).title.count == 256)
precondition(WindowPickerState.boundedNote(String(repeating: "n", count: 400)).unicodeScalars.count == WindowPickerState.maxNote)

// Wire: bounded, two lowercase UUIDs for a choose, a page below the cap and a lowercase offer on a request; every
// new field optional both ways.
let u = UUID().uuidString.lowercased()
precondition(WindowPickerMessage.parse(Data(#"{"action":"request"}"#.utf8)) == .init(action: .request))
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","page":3,"offer":"\#(u)"}"#.utf8)) == .init(action: .request, offer: u, page: 3))
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","page":10}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","page":-1}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","offer":"\#(u.uppercased())"}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"choose","offer":"\#(u)","id":"\#(u)"}"#.utf8)) != nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"choose","offer":"\#(u.uppercased())","id":"\#(u)"}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"choose","offer":"\#(u)"}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"open"}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(repeating: 32, count: 513)) == nil)
let old = #"{"macName":"M","windows":[],"active":{"none":{}}}"#
let legacyList = try! JSONDecoder().decode(WindowList.self, from: Data(old.utf8))
precondition(legacyList.windowPicker == nil)
let olderState = #"{"version":1,"state":"ready","offer":"\#(u)","choices":[{"id":"\#(u)","app":"A","title":"T"}]}"#
let decoded = try! JSONDecoder().decode(WindowPickerState.self, from: Data(olderState.utf8))
precondition(decoded.page == nil && decoded.pageCount == nil && decoded.choices![0].kind == nil && decoded.choices![0].detail == nil)

// A negotiated icon is scoped to the same offer and instance as its choice and present once per app per page.
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","icons":true}"#.utf8))?.icons == true)
let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAADgAAAA4CAYAAACohjseAAAAWklEQVR4nO3PsQ0AMAjAMP5/mp6BUnnIHs/O7M/N9QAgIOD9BCAg4L8B1gOsB1gPsB5gPcB6gPUA6wHWA6wHWA+wHmA9wHqA9QDrAdYDrAdYD7AeYD3AeoD1HnXiaOk3zCixAAAAAElFTkSuQmCC")!
let encodedIcon = WindowPickerIcon.encode(png)!
precondition(WindowPickerIcon.png(encodedIcon) == png)
var iconBroker = WindowPickerBroker()
guard case .lookup(let legacyLookup) = iconBroker.request(from: b, key: keyB, now: 0),
      case .lookup(let iconLookup) = iconBroker.request(from: a, key: keyA, includesIcons: true, now: 0) else {
    fatalError("expected two independent picker lookups")
}
precondition(iconBroker.fill(legacyLookup, sources: many, iconsByPID: [9: png], now: 1) == b)
precondition(iconBroker.fill(iconLookup, sources: many, iconsByPID: [9: png], now: 1) == a)
precondition(iconBroker.state(for: b, key: keyB).choices?.allSatisfy { $0.iconPNG == nil } == true)
precondition(iconBroker.state(for: a, key: keyB).choices == nil)
let iconPage = iconBroker.state(for: a, key: keyA)
precondition(iconPage == iconBroker.state(for: a, key: keyA))
precondition(iconPage.choices?.compactMap(\.iconPNG) == [encodedIcon])
precondition(iconBroker.request(from: a, key: keyA, page: 1, offer: iconPage.offer, now: 2) == .paged)
let nextIconPage = iconBroker.state(for: a, key: keyA)
precondition(iconPage.choices?.first?.appID == nextIconPage.choices?.first?.appID)
precondition(nextIconPage.choices?.compactMap(\.iconPNG) == [encodedIcon])

// The still ask and its 215: exactly five string keys of canonical distinct UUIDs, and a JPEG under
// the icon's per-image cap. The wire parses it; whether the choice is in the frozen list is the
// session's, above.
let stillOffer = UUID().uuidString.lowercased()
let stillGeneration = UUID().uuidString.lowercased()
let stillChoice = UUID().uuidString.lowercased()
let stillAsk = #"{"action":"artwork","kind":"still","offer":"\#(stillOffer)","generation":"\#(stillGeneration)","choice":"\#(stillChoice)"}"#
precondition(Data(stillAsk.utf8).count == 182, "the documented ask is 182 bytes")
precondition(WindowPickerMessage.parseExactStill(Data(stillAsk.utf8))?.offer == stillOffer
             && WindowPickerMessage.parseExactStill(Data(stillAsk.utf8))?.generation == stillGeneration
             && WindowPickerMessage.parseExactStill(Data(stillAsk.utf8))?.choice == stillChoice)
for invalid in [stillAsk.replacingOccurrences(of: "\"still\"", with: "\"icon\""),
                stillAsk.replacingOccurrences(of: "\"choice\"", with: "\"extra\":\"x\",\"choice\""),
                stillAsk.replacingOccurrences(of: "\"still\"", with: "\"still\",\"kind\":\"still\""),
                stillAsk.replacingOccurrences(of: stillOffer, with: stillGeneration),
                stillAsk.replacingOccurrences(of: stillChoice, with: stillOffer),
                stillAsk.replacingOccurrences(of: stillChoice, with: stillGeneration),
                stillAsk.replacingOccurrences(of: stillOffer, with: stillOffer.uppercased()),
                stillAsk.replacingOccurrences(of: stillChoice, with: "not-a-uuid")] {
    precondition(WindowPickerMessage.parseExactStill(Data(invalid.utf8)) == nil, "accepted \(invalid)")
}
precondition(WindowPickerMessage.parseExactStill(Data(repeating: 32, count: 513)) == nil)
precondition(WindowPickerMessage.parseExactIcons(Data(stillAsk.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(stillAsk.utf8)) == nil, "not the generic picker")
let stillBytes = Data([0xff, 0xd8, 0xff, 0xd9])
precondition(ExactWindowStill.encode(offer: stillOffer, choice: stillChoice, jpeg: stillBytes)
             == Data((stillOffer + stillChoice).utf8) + stillBytes)
precondition(ExactWindowStill.encode(offer: stillOffer, choice: stillOffer, jpeg: stillBytes) == nil)
precondition(ExactWindowStill.encode(offer: stillOffer, choice: stillChoice, jpeg: png) == nil)
precondition(ExactWindowStill.encode(offer: stillOffer, choice: stillChoice,
                                     jpeg: stillBytes + Data(repeating: 0, count: ExactWindowStill.maxJPEGBytes)) == nil)

// Invalid icon types keep labels selectable. Bound a full page including worst-case JSON slash escaping.
let badIcon = #"{"id":"\#(u)","app":"A","title":"T","iconPNG":42}"#
let badChoice = Wire.decode(WindowPickerState.Choice.self, from: Data(badIcon.utf8))
precondition(badChoice?.iconPNG == nil && badChoice?.title == "T")
var largeDimensions = png
largeDimensions[18] = 255
precondition(WindowPickerIcon.png(largeDimensions.base64EncodedString()) == nil)
let maxIcon = png + Data(repeating: 255, count: WindowPickerIcon.maxPNGBytes - png.count)
precondition(WindowPickerIcon.encode(maxIcon + Data([255])) == nil)
let maxSources = (0..<WindowPickerState.maxChoices).map { i in
    WindowPickerBroker.Source(windowID: UInt32(i + 1), pid: Int32(i + 1), launched: date,
                              app: String(repeating: "😀", count: WindowPickerState.maxApp),
                              title: String(repeating: "😀", count: WindowPickerState.maxTitle), bundleID: "")
}
let maxIcons = Dictionary(uniqueKeysWithValues: maxSources.map { ($0.pid, maxIcon) })
guard case .lookup(let maxLookup) = iconBroker.request(from: a, key: keyA, includesIcons: true, now: 3) else {
    fatalError("expected fresh lookup")
}
precondition(iconBroker.fill(maxLookup, sources: maxSources, iconsByPID: maxIcons, now: 4) == a)
var maxList = WindowList(macName: "M", windows: [], active: .none)
maxList.windowPicker = iconBroker.state(for: a, key: keyA)
precondition(maxList.windowPicker?.choices?.compactMap(\.iconPNG).count == WindowPickerState.maxChoices)
let maxPageBytes = Wire.encode(maxList).count
precondition(maxPageBytes < min(2 << 20, StreamMessage.maxOtherHostPayload))
print("Window picker icons: full escaped JSON page \(maxPageBytes) bytes.")

var list = WindowList(macName: "M", windows: [], active: .none)
list.windowPicker = first
let json = String(decoding: try! JSONEncoder().encode(list), as: UTF8.self)
precondition(json.contains(#""windowPicker":{"#) && json.contains(#""state":"ready""#) && json.contains(#""pageCount":1"#))
print("Window picker: no per-choice confirmation for a paired session, no picker for an unknown, unpaired, revoked or locked one, fixed pages of one snapshot, grouped app-instance catalog, per-key spacing and cooldown across reconnects, tickets voided by Stop and revocation during pending awaits, terminal denied with a note, bounded expiry, same-key same-route handoff, privacy-safe labels.")

// A sibling publication completes a first pick, while a pick from an active window still
// owns its pending handoff. A waiting pick cannot carry into a different host launch.
var arrived = WindowList(macName: "Mac", windows: [], active: .window(2))
arrived.scopedWindow = true
arrived.launchID = "launch-a"
func endsChoice(from source: StreamSource, launch: String = "launch-a", list: WindowList) -> Bool {
    WindowPickerState.endsWaitingChoice(source: source, macID: "mac-a", launchID: launch,
                                       currentMacID: "mac-a", list: list)
}
precondition(!endsChoice(from: .window(1), list: arrived) && endsChoice(from: .none, list: arrived))
var restarted = arrived
restarted.active = .none
restarted.launchID = "launch-b"
precondition(endsChoice(from: .none, list: restarted))

// Denial cooldown is its own clock. A request inside it is ignored and the note stays. The next lookup is
// accepted at exactly the cooldown, after spacing has already elapsed. This broker is not the one above.
var cooled = WindowPickerBroker()
let openedAt = 1_700_000_000.0
guard case .lookup(let cooledLookup) = cooled.request(from: a, key: keyA, now: openedAt) else { fatalError("cooldown lookup") }
precondition(cooled.fill(cooledLookup, sources: [one], now: openedAt) == a)
let cooledList = cooled.state(for: a, key: keyA)
let cooledTicket = grant(cooled.choose(offer: cooledList.offer!, id: cooledList.choices![0].id, from: a, key: keyA, now: openedAt + 1))!.1
let deniedAt = openedAt + 1
precondition(cooled.fail(cooledTicket, note: ExactWindowGrant.staleNote, now: deniedAt))
precondition(cooled.state(for: a, key: keyA).state == .denied && cooled.state(for: a, key: keyA).note == ExactWindowGrant.staleNote)
precondition(deniedAt + WindowPickerBroker.requestSpacing - openedAt >= WindowPickerBroker.requestSpacing)
precondition(cooled.request(from: a, key: keyA, now: deniedAt + WindowPickerBroker.requestSpacing) == .ignored)
precondition(cooled.request(from: a, key: keyA, now: deniedAt + WindowPickerBroker.deniedCooldown - 0.001) == .ignored)
let stillDenied = cooled.state(for: a, key: keyA)
precondition(stillDenied.state == .denied && stillDenied.note == ExactWindowGrant.staleNote && stillDenied.choices == nil)
guard case .lookup(let refreshed) = cooled.request(from: a, key: keyA, now: deniedAt + WindowPickerBroker.deniedCooldown) else {
    fatalError("a fresh list is accepted at the denial cooldown")
}
precondition(cooled.state(for: a, key: keyA).state == .pending)
precondition(cooled.fill(refreshed, sources: [one], now: deniedAt + WindowPickerBroker.deniedCooldown) == a)
precondition(cooled.state(for: a, key: keyA).state == .ready && cooled.state(for: a, key: keyA).note == nil)

func exactFacts(locked: Bool = false, routeCurrent: Bool = true, captureAllowed: Bool = true,
                ownerTerminated: Bool = false, ownerHidden: Bool = false, launchMatches: Bool = true,
                exactOnScreen: Bool = true, exactOffScreen: Bool = false, retitled: Bool = false,
                replaced: Bool = false, boundsMatch: Bool = true) -> ExactWindowFacts {
    ExactWindowFacts(locked: locked, routeCurrent: routeCurrent, captureAllowed: captureAllowed,
                     ownerTerminated: ownerTerminated, ownerHidden: ownerHidden, launchMatches: launchMatches,
                     exactOnScreen: exactOnScreen, exactOffScreen: exactOffScreen, retitled: retitled,
                     replaced: replaced, boundsMatch: boundsMatch)
}
let sameWindow = exactFacts()
precondition(ExactWindowGrant.decide(sameWindow, lastAttempt: false) == .grant)
precondition(ExactWindowGrant.decide(sameWindow, lastAttempt: true) == .grant)
precondition(ExactWindowGrant.decide(exactFacts(locked: true, routeCurrent: false, retitled: true, boundsMatch: false), lastAttempt: true) == .refuse(.lock))
precondition(ExactWindowGrant.decide(exactFacts(routeCurrent: false, captureAllowed: false), lastAttempt: true) == .refuse(.route))
precondition(ExactWindowGrant.decide(exactFacts(captureAllowed: false, retitled: true), lastAttempt: true) == .refuse(.access))
precondition(ExactWindowGrant.decide(exactFacts(retitled: true), lastAttempt: false) == .refuse(.retitled))
precondition(ExactWindowGrant.decide(exactFacts(replaced: true), lastAttempt: false) == .refuse(.vanished))
precondition(ExactWindowGrant.decide(exactFacts(ownerTerminated: true), lastAttempt: false) == .refuse(.vanished))
precondition(ExactWindowGrant.decide(exactFacts(launchMatches: false), lastAttempt: false) == .refuse(.vanished))
precondition(ExactWindowGrant.decide(exactFacts(boundsMatch: false), lastAttempt: false) == .retrySame)
precondition(ExactWindowGrant.decide(exactFacts(boundsMatch: false), lastAttempt: true) == .refuse(.bounds))
precondition(ExactWindowGrant.decide(exactFacts(exactOnScreen: false, exactOffScreen: true, boundsMatch: false), lastAttempt: false) == .retrySame)
precondition(ExactWindowGrant.decide(exactFacts(exactOnScreen: false, exactOffScreen: true, boundsMatch: false), lastAttempt: true) == .refuse(.vanished))
precondition(ExactWindowGrant.decide(exactFacts(exactOnScreen: false, boundsMatch: false), lastAttempt: true) == .refuse(.vanished))
precondition(ExactWindowGrant.decide(exactFacts(ownerHidden: true), lastAttempt: false) == .retrySame)
precondition(ExactWindowGrant.decide(exactFacts(ownerHidden: true), lastAttempt: true) == .refuse(.vanished))
precondition(ExactWindowGrant.staleNote == "That window is no longer available to share.")
precondition([ExactWindowGrant.Reason.lock, .route, .access, .vanished, .retitled, .bounds].map(\.rawValue)
    == ["lock", "route", "access", "vanished", "retitled", "bounds"])
print("Window picker: exact grant retries only the same window, and a denial keeps its note through the cooldown.")

let sibling = WindowPickerBroker.Source(windowID: 42, pid: one.pid, launched: one.launched,
                                        app: one.app, title: one.title, bundleID: one.bundleID)
var follow = WindowPickerBroker()
let following = follow.beginFollow(from: a, key: keyA, now: 0)!
precondition(follow.hold(following, source: sibling, route: home, now: 1))
let resumedSibling = follow.takeHandoff(for: keyA, route: home, now: 2)
precondition(resumedSibling?.source == sibling && resumedSibling?.source.windowID != one.windowID
             && resumedSibling?.revealedWindow == nil)
var explicit = WindowPickerBroker()
guard case .lookup(let openRequest) = explicit.request(from: a, key: keyA, now: 0) else {
    fatalError("no explicit chooser")
}
precondition(explicit.beginFollow(from: a, key: keyA, now: 1) == nil)
var timedOutLookup = explicit
precondition(timedOutLookup.beginFollow(from: a, key: keyA, now: WindowPickerBroker.lookupTimeout) != nil)
precondition(explicit.fill(openRequest, sources: [one, sibling], now: 1) == a)
precondition(explicit.state(for: a, key: keyA).state == .ready)
let offerDeadline = 1 + WindowPickerBroker.offerLifetime
precondition(explicit.beginFollow(from: a, key: keyA, now: offerDeadline - 0.01) == nil)
var supersededOffer = explicit
let siblingPick = supersededOffer.beginFollow(from: a, key: keyA, now: 2, supersedingOffer: true)
precondition(siblingPick != nil && supersededOffer.liveOffers[a] == nil)
precondition(supersededOffer.beginFollow(from: a, key: keyA, now: 2, supersedingOffer: true) == nil)
var elapsedOffer = explicit
precondition(elapsedOffer.beginFollow(from: a, key: keyA, now: offerDeadline) != nil)
precondition(explicit.expire(now: offerDeadline))
precondition(explicit.beginFollow(from: a, key: keyA, now: offerDeadline) != nil)
print("Window picker: exact sibling handoff, live chooser blocks, expired chooser allows follow.")

let offeredKinds: [WindowPickerBroker.Source.Kind] = [.window, .minimized, .app(hidden: false), .app(hidden: true)]
precondition(offeredKinds.filter { $0.allowsOwner(isRegular: false) } == [.window])
precondition(offeredKinds.allSatisfy { $0.allowsOwner(isRegular: true) })
print("Window picker: a scoped accessory owner can offer exact on-screen windows only.")

// Optional stable bundleID: populated from the authenticated broker source; malformed or absent
// values degrade cleanly without breaking choice decoding or reusing ephemeral appIDs.
let withBundle = ready(a, keyA, at: 8_000_000, sources: [one, two]).choices!
precondition(withBundle[0].bundleID == "x.notes" && withBundle[1].bundleID == "x.b")
let decodedMalformed = Wire.decode(WindowPickerState.Choice.self, from: Data(#"{"id":"\#(one.windowID)","app":"Notes","title":"T","bundleID":"bad id\n"}"#.utf8))
precondition(decodedMalformed?.app == "Notes" && decodedMalformed?.bundleID == nil)
let decodedLegacy = Wire.decode(WindowPickerState.Choice.self, from: Data(#"{"id":"\#(one.windowID)","app":"Notes","title":"T"}"#.utf8))
precondition(decodedLegacy?.app == "Notes" && decodedLegacy?.bundleID == nil)
print("Window picker: optional stable bundleID decodes safely and drops malformed values.")

// Opt-in closed last-shared app reopen: signed per-pairing host record, page-0 placement even when
// closed or beyond 48 choices, strict opt-in negotiation, and fail-closed on tamper/unpair/re-pair/lock/Stop/stale.
do {
    let macKey = RemoteKey.generate()!
    let otherMacKey = RemoteKey.generate()!
    let macPub = SecKeyCopyPublicKey(macKey)!
    let macID = MacID.make(fingerprint: RemoteIdentity(privateKey: macKey)!.fingerprint)
    let devA = Data(repeating: 0x11, count: 32)
    let devB = Data(repeating: 0x22, count: 32)
    let fpA = Base64URL.encode(devA)
    let fpB = Base64URL.encode(devB)
    let sign: (Data) -> Data? = { msg in
        SecKeyCreateSignature(macKey, .ecdsaSignatureMessageX962SHA256, msg as CFData, nil) as Data?
    }
    let verify: (Data, Data) -> Bool = { msg, sig in
        SecKeyVerifySignature(macPub, .ecdsaSignatureMessageX962SHA256, msg as CFData, sig as CFData, nil)
    }
    let signOther: (Data) -> Data? = { msg in
        SecKeyCreateSignature(otherMacKey, .ecdsaSignatureMessageX962SHA256, msg as CFData, nil) as Data?
    }

    var store = LastSharedAppStore()
    let paired: [String: Double] = [fpA: 1_700_000_000, fpB: 1_700_000_100]
    let recA = store.recordConfirmedShare(deviceKey: devA, pairedAt: 1_700_000_000, macID: macID,
                                          bundleID: "com.anthropic.claudefordesktop",
                                          bundlePath: "/Applications/Claude.app",
                                          ownBundleID: "dev.appshare.mac",
                                          confirmedAt: 1_700_000_500, sign: sign)
    precondition(recA != nil && recA?.record.generation == 1)
    let recB = store.recordConfirmedShare(deviceKey: devB, pairedAt: 1_700_000_100, macID: macID,
                                          bundleID: "com.apple.Notes",
                                          bundlePath: "/System/Applications/Notes.app",
                                          ownBundleID: "dev.appshare.mac",
                                          confirmedAt: 1_700_000_600, sign: sign)
    precondition(recB != nil && recB?.record.generation == 1)
    // Every failure to remember a newer confirmed share removes the previous app for its device.
    let invalidShares: [(bundle: String, path: String?, canSign: Bool)] = [
        ("dev.appshare.mac", "/Applications/AppShare.app", true),
        ("bad id", "/Applications/Bad.app", true),
        ("com.example.tool", "/usr/bin/env", true),
        ("com.example.tool", nil, true),
        ("com.example.tool", "/Applications/Tool.app", false),
    ]
    for invalid in invalidShares {
        var updated = store
        precondition(updated.recordConfirmedShare(deviceKey: devA, pairedAt: 1_700_000_000, macID: macID,
                                                 bundleID: invalid.bundle, bundlePath: invalid.path,
                                                 ownBundleID: "dev.appshare.mac", confirmedAt: 1_700_000_700,
                                                 sign: { invalid.canSign ? sign($0) : nil }) == nil)
        var reloaded = LastSharedAppStore()
        precondition(!reloaded.restore(updated.encodedSnapshot()!, macID: macID, pairedAtByFingerprint: paired,
                                       ownBundleID: "dev.appshare.mac", verify: verify))
        precondition(reloaded.count == 1 && reloaded.verifiedRecord(for: devA, macID: macID,
                                                                   pairedAtByFingerprint: paired,
                                                                   ownBundleID: "dev.appshare.mac", verify: verify) == nil)
        precondition(reloaded.verifiedRecord(for: devB, macID: macID, pairedAtByFingerprint: paired,
                                            ownBundleID: "dev.appshare.mac", verify: verify)?.bundleID == "com.apple.Notes")
    }
    precondition(store.verifiedRecord(for: devA, macID: macID, pairedAtByFingerprint: paired,
                                      ownBundleID: "dev.appshare.mac", verify: verify)?.bundleID == "com.anthropic.claudefordesktop")
    precondition(store.verifiedRecord(for: devB, macID: macID, pairedAtByFingerprint: paired,
                                      ownBundleID: "dev.appshare.mac", verify: verify)?.bundleID == "com.apple.Notes")

    // Persistence round-trip rejects tampered bundleID/path, foreign signature, foreign macID, unpair, and re-pair pairedAt change.
    let snapshot = store.encodedSnapshot()!
    var restored = LastSharedAppStore()
    precondition(!restored.restore(snapshot, macID: macID, pairedAtByFingerprint: paired,
                                   ownBundleID: "dev.appshare.mac", verify: verify))
    precondition(restored.verifiedRecord(for: devA, macID: macID, pairedAtByFingerprint: paired,
                                         ownBundleID: "dev.appshare.mac", verify: verify)?.bundlePath == "/Applications/Claude.app")
    // Tampered bundlePath in persisted defaults fails verification.
    var tamperedMap = try! JSONDecoder().decode([String: SignedLastSharedAppRecord].self, from: snapshot)
    tamperedMap[fpA]!.record.bundlePath = "/Applications/Terminal.app"
    let tamperedData = try! JSONEncoder().encode(tamperedMap)
    var tamperedStore = LastSharedAppStore()
    precondition(tamperedStore.restore(tamperedData, macID: macID, pairedAtByFingerprint: paired,
                                       ownBundleID: "dev.appshare.mac", verify: verify))
    precondition(tamperedStore.verifiedRecord(for: devA, macID: macID, pairedAtByFingerprint: paired,
                                              ownBundleID: "dev.appshare.mac", verify: verify) == nil)
    precondition(tamperedStore.verifiedRecord(for: devB, macID: macID, pairedAtByFingerprint: paired,
                                              ownBundleID: "dev.appshare.mac", verify: verify)?.bundleID == "com.apple.Notes")
    // Foreign-Mac signature or wrong macID fails closed.
    var foreignStore = LastSharedAppStore()
    _ = foreignStore.recordConfirmedShare(deviceKey: devA, pairedAt: 1_700_000_000, macID: macID,
                                          bundleID: "com.apple.Notes", bundlePath: "/System/Applications/Notes.app",
                                          ownBundleID: "dev.appshare.mac", confirmedAt: 1_700_000_800, sign: signOther)
    precondition(foreignStore.verifiedRecord(for: devA, macID: macID, pairedAtByFingerprint: paired,
                                             ownBundleID: "dev.appshare.mac", verify: verify) == nil)
    precondition(restored.verifiedRecord(for: devA, macID: "OTHERMACID000000", pairedAtByFingerprint: paired,
                                         ownBundleID: "dev.appshare.mac", verify: verify) == nil)
    // Unpair or re-pair (new pairedAt) invalidates device A while keeping device B.
    let repaired: [String: Double] = [fpA: 1_700_009_999, fpB: 1_700_000_100]
    precondition(restored.verifiedRecord(for: devA, macID: macID, pairedAtByFingerprint: repaired,
                                         ownBundleID: "dev.appshare.mac", verify: verify) == nil)
    precondition(restored.prune(pairedAtByFingerprint: repaired, macID: macID,
                                ownBundleID: "dev.appshare.mac", verify: verify))
    precondition(restored.count == 1 && restored.verifiedRecord(for: devB, macID: macID, pairedAtByFingerprint: repaired,
                                                                ownBundleID: "dev.appshare.mac", verify: verify)?.bundleID == "com.apple.Notes")

    // Wire negotiation & broker gating: legacy viewer never receives closedApp; opted-in viewer gets
    // at most one closedApp pinned on page 0 (even with >48 open windows or 0 running apps), and
    // explicit choose grants a normal ticket while refusing closedApp handoff/stale tokens/Stop/lock.
    precondition(WindowPickerMessage.parse(Data(#"{"action":"request","icons":true,"reopenLast":true}"#.utf8))?.reopenLast == true)
    precondition(WindowPickerMessage.parse(Data(#"{"action":"choose","offer":"\#(u)","id":"\#(u)","reopenLast":true}"#.utf8)) == nil)
    let closedClaude = WindowPickerBroker.Source(
        windowID: 0, pid: 0, launched: .launchServices(Date(timeIntervalSince1970: 0)),
        app: "Claude", title: "", bundleID: "com.anthropic.claudefordesktop",
        kind: .closedApp(bundlePath: "/Applications/Claude.app")
    )
    let closedSecond = WindowPickerBroker.Source(
        windowID: 0, pid: 0, launched: .launchServices(Date(timeIntervalSince1970: 0)),
        app: "Notes", title: "", bundleID: "com.apple.Notes",
        kind: .closedApp(bundlePath: "/System/Applications/Notes.app")
    )
    let bigRunning = (0..<60).map { i in
        WindowPickerBroker.Source(windowID: UInt32(500 + i), pid: 50, launched: date, app: "Arc", title: "Tab \(i)", bundleID: "x.arc")
    } + [WindowPickerBroker.Source(windowID: 999, pid: 51, launched: date, app: "Zed", title: "Main", bundleID: "x.zed")]
    // Running preferredBundleID moves to page 0 without inventing a closed row.
    let prioritizedRunning = WindowPickerCatalog.arrange(bigRunning, preferredBundleID: "x.zed")
    precondition(prioritizedRunning.first?.bundleID == "x.zed")
    // Legacy client (includesReopenLast: false) drops closedApp completely.
    var reopenBroker = WindowPickerBroker()
    guard case .lookup(let legacyReq) = reopenBroker.request(from: b, key: keyB, includesIcons: true, includesReopenLast: false, now: 100),
          case .lookup(let optInReq) = reopenBroker.request(from: a, key: keyA, includesIcons: true, includesReopenLast: true, now: 100) else {
        fatalError("expected lookups")
    }
    precondition(reopenBroker.fill(legacyReq, sources: [closedClaude] + bigRunning, iconsByPID: [50: png], closedAppIcon: png, now: 100) == b)
    let legacyPage = reopenBroker.state(for: b, key: keyB)
    precondition(legacyPage.choices?.allSatisfy { $0.kind != WindowPickerState.Choice.reopenKind } == true)
    // Opted-in client gets at most ONE closedApp on page 0 with icon and detail, even if two were supplied.
    precondition(reopenBroker.fill(optInReq, sources: [closedClaude, closedSecond] + bigRunning, iconsByPID: [50: png], closedAppIcon: png, now: 100) == a)
    let optInPage0 = reopenBroker.state(for: a, key: keyA)
    precondition(optInPage0.page == 0 && optInPage0.pageCount == 2)
    precondition(optInPage0.choices?.first?.kind == WindowPickerState.Choice.reopenKind)
    precondition(optInPage0.choices?.first?.app == "Claude" && optInPage0.choices?.first?.detail == WindowPickerState.Choice.reopenDetail)
    precondition(optInPage0.choices?.first?.iconPNG == encodedIcon && optInPage0.choices?.first?.bundleID == "com.anthropic.claudefordesktop")
    precondition(optInPage0.choices?.filter { $0.kind == WindowPickerState.Choice.reopenKind }.count == 1)
    // Page 1 has no duplicate closedApp.
    precondition(reopenBroker.request(from: a, key: keyA, page: 1, offer: optInPage0.offer, now: 100.5) == .paged)
    let optInPage1 = reopenBroker.state(for: a, key: keyA)
    precondition(optInPage1.choices?.allSatisfy { $0.kind != WindowPickerState.Choice.reopenKind } == true)
    // Explicit choose consumes offer and grants ticket; closedApp cannot be held directly in a handoff.
    let (pickedClosed, closedTicket) = grant(reopenBroker.choose(offer: optInPage0.offer!, id: optInPage0.choices![0].id,
                                                                 from: a, key: keyA, now: 101))!
    precondition(pickedClosed == closedClaude && reopenBroker.isCurrent(closedTicket))
    precondition(!reopenBroker.hold(closedTicket, source: closedClaude, route: home, now: 101))
    // Replay of consumed offer fails closed.
    precondition(reopenBroker.choose(offer: optInPage0.offer!, id: optInPage0.choices![0].id, from: a, key: keyA, now: 101) == .ignored)
    // Manual Stop / lock voids the in-flight closed-app ticket immediately.
    reopenBroker.cancelAll(now: 102)
    precondition(!reopenBroker.isCurrent(closedTicket) && reopenBroker.state(for: a, key: keyA).state == .denied)
    // Lock -> unlock resets broker offers while preserving host store, then serves a brand-new fresh offer on page 0 even with 0 running apps.
    precondition(!WindowPickerGate.offers(scopedMode: true, policy: true, unlocked: false, shuttingDown: false,
                                          revoked: false, key: devA, paired: true, otherRecipientLive: false,
                                          manualGrant: false, reservedByOther: false))
    reopenBroker = WindowPickerBroker()
    precondition(WindowPickerGate.offers(scopedMode: true, policy: true, unlocked: true, shuttingDown: false,
                                         revoked: false, key: devA, paired: true, otherRecipientLive: false,
                                         manualGrant: false, reservedByOther: false))
    guard case .lookup(let postUnlockReq) = reopenBroker.request(from: a, key: devA, includesIcons: true, includesReopenLast: true, now: 200) else {
        fatalError("expected post-unlock lookup")
    }
    precondition(reopenBroker.fill(postUnlockReq, sources: [closedClaude], closedAppIcon: png, now: 200) == a)
    let postUnlockPage = reopenBroker.state(for: a, key: devA)
    precondition(postUnlockPage.offer != optInPage0.offer && postUnlockPage.choices?.count == 1
                 && postUnlockPage.choices?[0].kind == WindowPickerState.Choice.reopenKind)
    // If the app is already running, closedApp for the same bundleID is suppressed.
    let runningClaude = WindowPickerBroker.Source(windowID: 77, pid: 77, launched: date, app: "Claude", title: "Chat",
                                                  bundleID: "com.anthropic.claudefordesktop")
    guard case .lookup(let runningReq) = reopenBroker.request(from: a, key: devA, includesReopenLast: true, now: 205) else {
        fatalError("expected running lookup")
    }
    precondition(reopenBroker.fill(runningReq, sources: [closedClaude, runningClaude], now: 205) == a)
    let runningPage = reopenBroker.state(for: a, key: devA)
    precondition(runningPage.choices?.count == 1 && runningPage.choices?[0].kind == WindowPickerState.Choice.windowKind)
    print("Window picker: signed per-pairing closed-app reopen, opt-in negotiation, page-0 placement, and post-unlock fail-closed checks passed.")
}

do {
    let source = WindowPickerBroker.Source(windowID: 0, pid: 0, launched: date, app: "Notes", title: "",
                                           bundleID: "com.apple.Notes",
                                           kind: .installedApp(bundlePath: "/System/Applications/Notes.app"))
    let openApp = WindowPickerBroker.Source(windowID: 100, pid: 35, launched: date, app: "Music", title: "Library",
                                            bundleID: "com.apple.Music")
    let duplicate = WindowPickerBroker.Source(windowID: 0, pid: 0, launched: date, app: "Music", title: "",
                                              bundleID: openApp.bundleID,
                                              kind: .installedApp(bundlePath: "/System/Applications/Music.app"))
    var broker = WindowPickerBroker()
    guard case .lookup(let running) = broker.request(from: a, key: keyA, now: 200) else {
        fatalError("expected running catalog")
    }
    _ = broker.fill(running, sources: [openApp, source], now: 200)
    let runningOffer = broker.state(for: a, key: keyA)
    precondition(runningOffer.catalog == nil && runningOffer.choices?.count == 1)

    guard case .lookup(let installed) = broker.request(from: a, key: keyA, includesIcons: true,
                                                       includesAllApps: true, now: 200.1) else {
        fatalError("expected installed catalog after switching modes")
    }
    precondition(broker.state(for: a, key: keyA).catalog == WindowPickerState.installedCatalog)
    let sources = WindowPickerCatalog.withInstalledApps(running: [openApp], installed: [source, duplicate])
    precondition(sources == [openApp, source])
    _ = broker.fill(installed, sources: sources, installedIcons: [source.bundleID: png], now: 200.1)
    let offer = broker.state(for: a, key: keyA)
    precondition(offer.catalog == WindowPickerState.installedCatalog && offer.offer != runningOffer.offer)
    let row = offer.choices![1]
    precondition(row.kind == WindowPickerState.Choice.installedKind && row.iconPNG == encodedIcon
                 && row.detail == WindowPickerState.Choice.installedDetail)
    precondition(!String(decoding: Wire.encode(offer), as: UTF8.self).contains("/System/Applications"))
    let (selected, ticket) = grant(broker.choose(offer: offer.offer!, id: row.id, from: a, key: keyA, now: 201))!
    precondition(selected == source && broker.isCurrent(ticket))
    precondition(!broker.hold(ticket, source: source, route: home, now: 201))
    broker.revoke(key: keyA)
    precondition(!broker.isCurrent(ticket) && broker.state(for: a, key: keyA).catalog == nil)
    precondition(WindowPickerMessage.parse(Data(#"{"action":"request","allApps":true}"#.utf8))?.allApps == true)
    precondition(WindowPickerMessage.parse(Data(#"{"action":"request","offer":"\#(u)","allApps":true}"#.utf8)) == nil)
    precondition(WindowPickerMessage.parse(Data(#"{"action":"choose","offer":"\#(u)","id":"\#(u)","allApps":true}"#.utf8)) == nil)
    print("Window picker: installed opt-in, running-app deduplication, opaque selection, and revoke checks passed.")
}

// Named-offer search filters the frozen snapshot. The offer UUID and choice ids stay put, and a query
// that is not on that live offer does not look the catalog up again.
let searchSession = ObjectIdentifier(NSNumber.self)
var searchBroker = WindowPickerBroker()
let notesDate = WindowOwnerLaunch.launchServices(Date(timeIntervalSince1970: 9))
let draft = WindowPickerBroker.Source(windowID: 1, pid: 4, launched: notesDate, app: "Café Notes", title: "Draft", bundleID: "x.notes")
let budget = WindowPickerBroker.Source(windowID: 2, pid: 4, launched: notesDate, app: "Café Notes", title: "Budget", bundleID: "x.notes", label: "Budget · 2")
let inbox = WindowPickerBroker.Source(windowID: 3, pid: 5, launched: notesDate, app: "Mail", title: "Inbox", bundleID: "x.mail")
let hiddenApp = WindowPickerBroker.Source(windowID: 0, pid: 6, launched: notesDate, app: "Calculator", title: "", bundleID: "x.calc", kind: .app(hidden: true))
guard case .lookup(let searchLookup) = searchBroker.request(from: searchSession, key: keyA, now: 0) else {
    fatalError("search lookup")
}
let searchPending = searchBroker.state(for: searchSession, key: keyA)
precondition(searchPending.state == .pending && searchPending.search == nil && searchPending.query == nil)
precondition(searchBroker.fill(searchLookup, sources: [draft, budget, inbox, hiddenApp], now: 0) == searchSession)
let searchOpen = searchBroker.state(for: searchSession, key: keyA)
precondition(searchOpen.state == .ready && searchOpen.search == 1 && searchOpen.query == nil && searchOpen.choices?.count == 4)
let searchOffer = searchOpen.offer!
let draftID = searchOpen.choices![0].id
let budgetID = searchOpen.choices![1].id
let inboxID = searchOpen.choices![2].id
let hiddenID = searchOpen.choices![3].id
precondition(searchOpen.choices![0].appID == searchOpen.choices![1].appID && searchOpen.choices![0].appID != searchOpen.choices![2].appID)
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: "cafe", now: 1) == .paged)
let cafe = searchBroker.state(for: searchSession, key: keyA)
precondition(cafe.offer == searchOffer && cafe.search == 1 && cafe.query == "cafe" && cafe.page == 0 && cafe.pageCount == 1)
precondition(cafe.choices?.map(\.id) == [draftID, budgetID])
let cafeRound = try! JSONDecoder().decode(WindowPickerState.self, from: try! JSONEncoder().encode(cafe))
precondition(cafeRound.search == 1 && cafeRound.query == "cafe" && cafeRound.offer == searchOffer)
precondition(searchBroker.request(from: searchSession, key: keyA, page: 0, offer: searchOffer, now: 1.1) == .paged)
precondition(searchBroker.state(for: searchSession, key: keyA).query == "cafe" && searchBroker.state(for: searchSession, key: keyA).choices?.count == 2)
let cafeHeld = searchBroker.state(for: searchSession, key: keyA)
precondition(searchBroker.request(from: searchSession, key: keyA, offer: UUID().uuidString.lowercased(), query: "mail", now: 1.2) == .ignored)
precondition(searchBroker.request(from: searchSession, key: keyB, offer: searchOffer, query: "mail", now: 1.3) == .ignored)
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: "a\n", now: 1.4) == .ignored)
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: String(repeating: "x", count: 129), now: 1.5) == .ignored)
precondition(searchBroker.state(for: searchSession, key: keyA) == cafeHeld)
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: "MAIL", now: 1.6) == .paged)
precondition(searchBroker.state(for: searchSession, key: keyA).choices?.map(\.id) == [inboxID])
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: "hidden", now: 1.7) == .paged)
precondition(searchBroker.state(for: searchSession, key: keyA).choices?.map(\.id) == [hiddenID])
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: "", now: 1.8) == .paged)
let searchCleared = searchBroker.state(for: searchSession, key: keyA)
precondition(searchCleared.offer == searchOffer && searchCleared.query == "" && searchCleared.choices?.count == 4 && searchCleared.search == 1)
let clearedRound = try! JSONDecoder().decode(WindowPickerState.self, from: try! JSONEncoder().encode(searchCleared))
precondition(clearedRound.query == "" && clearedRound.search == 1)
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: "zzzz", now: 1.9) == .paged)
let searchEmpty = searchBroker.state(for: searchSession, key: keyA)
precondition(searchEmpty.choices?.isEmpty == true && searchEmpty.page == 0 && searchEmpty.pageCount == 1 && searchEmpty.offer == searchOffer && searchEmpty.query == "zzzz")
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer, query: "draft", now: 2) == .paged)
precondition(searchBroker.state(for: searchSession, key: keyA).choices?.map(\.id) == [draftID])
guard case .grant(let grantedDraft, let draftTicket) = searchBroker.choose(offer: searchOffer, id: draftID, from: searchSession, key: keyA, now: 3) else {
    fatalError("visible draft was not granted")
}
precondition(grantedDraft == draft)
searchBroker.finish(draftTicket)
guard case .lookup(let searchAgain) = searchBroker.request(from: searchSession, key: keyA, now: 10) else {
    fatalError("second search lookup")
}
precondition(searchBroker.fill(searchAgain, sources: [draft, budget, inbox], now: 10) == searchSession)
let searchSecond = searchBroker.state(for: searchSession, key: keyA)
let searchOffer2 = searchSecond.offer!
let hiddenBudget = searchSecond.choices![1].id
precondition(searchSecond.offer != searchOffer && searchSecond.choices![0].title == "Draft")
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer2, query: "draft", now: 10.1) == .paged)
precondition(searchBroker.choose(offer: searchOffer2, id: hiddenBudget, from: searchSession, key: keyA, now: 10.2) == .refused)
let searchDenied = searchBroker.state(for: searchSession, key: keyA)
precondition(searchDenied.state == .denied && searchDenied.search == nil && searchDenied.choices == nil)
precondition(searchBroker.request(from: searchSession, key: keyA, offer: searchOffer2, query: "cafe", now: 10.3) == .ignored)
precondition(searchBroker.state(for: searchSession, key: keyA).state == .denied)
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","offer":"\#(searchOffer)","query":"cafe"}"#.utf8))?.query == "cafe")
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","offer":"\#(searchOffer)","query":""}"#.utf8))?.query == "")
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","query":"cafe"}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"request","offer":"\#(searchOffer)","query":"a\n"}"#.utf8)) == nil)
precondition(WindowPickerMessage.parse(Data(#"{"action":"choose","offer":"\#(searchOffer)","id":"\#(draftID)","query":"cafe"}"#.utf8)) == nil)
precondition(WindowPickerMessage.isValidQuery("") && !WindowPickerMessage.isValidQuery(String(repeating: "y", count: 129)))

let pageSession = ObjectIdentifier(NSValue.self)
var pageSearch = WindowPickerBroker()
let hits = (0..<49).map { index in
    WindowPickerBroker.Source(windowID: UInt32(200 + index), pid: 9, launched: notesDate, app: "Hit", title: "Hit \(index)", bundleID: "x.hit")
}
let miss = WindowPickerBroker.Source(windowID: 300, pid: 10, launched: notesDate, app: "Miss", title: "Other", bundleID: "x.miss")
guard case .lookup(let pageLookup) = pageSearch.request(from: pageSession, key: keyA, now: 0) else { fatalError("page lookup") }
precondition(pageSearch.fill(pageLookup, sources: hits + [miss], now: 0) == pageSession)
let hitOffer = pageSearch.state(for: pageSession, key: keyA).offer!
precondition(pageSearch.request(from: pageSession, key: keyA, page: 1, offer: hitOffer, now: 0.1) == .paged)
let unfilteredTail = pageSearch.state(for: pageSession, key: keyA)
precondition(unfilteredTail.choices?.count == 2 && unfilteredTail.choices![0].title == "Hit 48" && unfilteredTail.choices![1].title == "Other")
let hit48 = unfilteredTail.choices![0].id
let missID = unfilteredTail.choices![1].id
precondition(pageSearch.request(from: pageSession, key: keyA, page: 0, offer: hitOffer, query: "Hit", now: 0.2) == .paged)
let hitPage = pageSearch.state(for: pageSession, key: keyA)
precondition(hitPage.offer == hitOffer && hitPage.search == 1 && hitPage.query == "Hit" && hitPage.pageCount == 2 && hitPage.choices?.count == 48)
precondition(hitPage.choices?.contains { $0.id == missID } != true && hitPage.choices![0].title == "Hit 0")
precondition(pageSearch.request(from: pageSession, key: keyA, page: 1, offer: hitOffer, now: 0.3) == .paged)
let hitTail = pageSearch.state(for: pageSession, key: keyA)
precondition(hitTail.query == "Hit" && hitTail.page == 1 && hitTail.choices?.map(\.id) == [hit48])
precondition(pageSearch.choose(offer: hitOffer, id: missID, from: pageSession, key: keyA, now: 0.4) == .refused)
precondition(pageSearch.state(for: pageSession, key: keyA).state == .denied)
print("Window picker: named-offer search keeps the offer and choice ids, pages the filtered snapshot, and refuses a hidden match.")
