import Foundation

// Inert check of the dedicated Terminal consent: the production wire types and the production
// host session, with no PTY, socket, prompt or clock. Success and failure cases both.

func u() -> String { UUID().uuidString.lowercased() }
func open(_ id: UUID) -> MacTerminal.Frame { .init(id: id, command: .open(columns: 80, rows: 24)) }

// MARK: Wire: the exact Terminal request, and nothing else

let g = u()
let exact = ViewerModeRequest(generation: g, mode: .terminal, terminalConsent: 1)
precondition(ViewerModeRequest.parse(Wire.encode(exact)) == exact)
// The legacy Terminal request still parses: existing clients keep their flow.
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: g, mode: .terminal))) != nil)
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: g, mode: .windows, terminalConsent: 1))) == nil)
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: g, mode: .terminal, terminalConsent: 2))) == nil)
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: g, mode: .terminal, display: u(), terminalConsent: 1))) == nil)
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: g, mode: .terminal, control: true, terminalConsent: 1))) == nil)
precondition(ViewerModeRequest.parse(Wire.encode(ViewerModeRequest(generation: "stale", mode: .terminal, terminalConsent: 1))) == nil)
precondition(ViewerModeRequest.parse(Data(#"{"generation":"\#(g)","mode":"terminal","terminalConsent":1,"extra":1}"#.utf8)) == nil)
precondition(ViewerModeRequest.parse(Data(#"{"generation":"\#(g)","mode":"terminal","terminalConsent":null}"#.utf8)) == nil)

// MARK: Consent values: canonical, nonzero, distinct

precondition(ViewerTerminalConsent(phase: .offered).valid)
precondition(ViewerTerminalConsent(phase: .pending, request: g).valid)
precondition(!ViewerTerminalConsent(phase: .pending, request: ViewerTerminalConsent.zeroUUID).valid)
precondition(!ViewerTerminalConsent(phase: .pending, request: g.uppercased()).valid)
precondition(ViewerTerminalConsent(phase: .granted, request: g, attachment: u()).valid)
precondition(!ViewerTerminalConsent(phase: .granted, request: g, attachment: g).valid)
precondition(!ViewerTerminalConsent(phase: .granted, request: g).valid)

// MARK: Hello: the raw six-field form, before the typed decode loses a null or a mixed key

let validHello = #"{"appVersion":"1.0","build":"1","protocol":1,"device":"iPad","viewerModes":1,"terminalConsent":1}"#
precondition(TerminalHello.judge(Data(validHello.utf8)) == .valid)
guard let decodedHello = Wire.decode(Hello.self, from: Data(validHello.utf8)) else { fatalError("the six-field Hello must decode") }
precondition(HostViewerModeSession.terminalConsentHello(decodedHello))
precondition(decodedHello.appVersion == "1.0" && decodedHello.build == "1" && decodedHello.device == "iPad")
precondition(decodedHello.`protocol` == SillProtocol.current)

// A present-but-null marker is not the legacy client: the typed decode reads it as absent, the raw judge does not.
let nullHello = #"{"appVersion":"1.0","build":"1","protocol":1,"device":"iPad","viewerModes":1,"terminalConsent":null}"#
precondition(TerminalHello.judge(Data(nullHello.utf8)) == .invalid)
precondition(Wire.decode(Hello.self, from: Data(nullHello.utf8))?.terminalConsent == nil)

func hello(_ replacing: String, with value: String) -> Data {
    Data(validHello.replacingOccurrences(of: "\"\(replacing)\":1", with: "\"\(replacing)\":\(value)").utf8)
}
// A mixed capability, a missing field, a wrong protocol or version, or a wrong wire type is refused.
precondition(TerminalHello.judge(Data(validHello.replacingOccurrences(of: "}", with: #","macTerminal":1}"#).utf8)) == .invalid)
precondition(TerminalHello.judge(Data(validHello.replacingOccurrences(of: #""device":"iPad","#, with: "").utf8)) == .invalid)
precondition(TerminalHello.judge(hello("protocol", with: "2")) == .invalid)
precondition(TerminalHello.judge(hello("protocol", with: "null")) == .invalid)
precondition(TerminalHello.judge(hello("viewerModes", with: "2")) == .invalid)
precondition(TerminalHello.judge(hello("viewerModes", with: "true")) == .invalid)
precondition(TerminalHello.judge(hello("viewerModes", with: "1.5")) == .invalid)
precondition(TerminalHello.judge(hello("terminalConsent", with: "0")) == .invalid)
precondition(TerminalHello.judge(hello("terminalConsent", with: #""1""#)) == .invalid)
// No marker at all is the legacy client, unchanged: its other keys are not this channel's business.
precondition(TerminalHello.judge(Data(#"{"appVersion":"1.0","protocol":1}"#.utf8)) == .absent)
precondition(TerminalHello.judge(Data(#"{"appVersion":"1.0","protocol":1,"macTerminal":1}"#.utf8)) == .absent)
precondition(TerminalHello.judge(Data("not json".utf8)) == .invalid)
// An escaped key is the same key and a bare integer token is an integer: the six-key form holds.
precondition(TerminalHello.judge(Data(#"{ "appVersion":"1.0", "build":"1", "protocol":1, "device":"iPad", "viewerModes":1, "termi\u006EalConsent":1 }"#.utf8)) == .valid)
// A repeated key, and a fraction or exponent that happens to equal an integer, are not that form.
precondition(TerminalHello.judge(Data(#"{"appVersion":"1.0","build":"1","protocol":1,"device":"iPad","viewerModes":1,"terminalConsent":1,"terminalConsent":1}"#.utf8)) == .invalid
    && TerminalHello.judge(Data(#"{"appVersion":"1.0","build":"1","protocol":1,"device":"iPad","viewerModes":1.0,"terminalConsent":1}"#.utf8)) == .invalid
    && TerminalHello.judge(Data(#"{"appVersion":"1.0","build":"1","protocol":1,"device":"iPad","viewerModes":1e0,"terminalConsent":1}"#.utf8)) == .invalid)

// The typed guard: the four ordinary values plus viewerModes and terminalConsent, protocol 1.
var hello = Hello(appVersion: "1.0", build: "1", protocol: 1, device: "iPad")
hello.viewerModes = 1
hello.terminalConsent = 1
precondition(HostViewerModeSession.terminalConsentHello(hello))
hello.`protocol` = 2
precondition(!HostViewerModeSession.terminalConsentHello(hello))
hello.`protocol` = nil
precondition(!HostViewerModeSession.terminalConsentHello(hello))
hello.`protocol` = 1
precondition(HostViewerModeSession.negotiatesTerminalConsent(version: 1, terminal: 1, encrypted: true,
                                                             paired: true, local: true))
precondition(!HostViewerModeSession.negotiatesTerminalConsent(version: 1, terminal: 1, encrypted: false,
                                                              paired: true, local: true))
precondition(!HostViewerModeSession.negotiatesTerminalConsent(version: 1, terminal: 1, encrypted: true,
                                                              paired: false, local: true))
precondition(!HostViewerModeSession.negotiatesTerminalConsent(version: 1, terminal: 1, encrypted: true,
                                                              paired: true, local: false))
precondition(!HostViewerModeSession.negotiatesTerminalConsent(version: 1, terminal: 2, encrypted: true,
                                                              paired: true, local: true))
precondition(!HostViewerModeSession.negotiatesTerminalConsent(version: nil, terminal: 1, encrypted: true,
                                                              paired: true, local: true))
for mixed in [1] {
    hello.macTerminal = mixed
    precondition(!HostViewerModeSession.terminalConsentHello(hello))
    hello.macTerminal = nil
    hello.singleWindow = mixed
    precondition(!HostViewerModeSession.terminalConsentHello(hello))
    hello.singleWindow = nil
    hello.approval = mixed
    precondition(!HostViewerModeSession.terminalConsentHello(hello))
    hello.approval = nil
    hello.mirrorAutomaticControl = mixed
    precondition(!HostViewerModeSession.terminalConsentHello(hello))
    hello.mirrorAutomaticControl = nil
    hello.scopedAudio = mixed
    precondition(!HostViewerModeSession.terminalConsentHello(hello))
    hello.scopedAudio = nil
}
precondition(HostViewerModeSession.terminalConsentHello(hello))

// MARK: Success: offered → pending → granted → one open

let session = HostViewerModeSession(terminalConsent: 1)
precondition(session.supportsTerminalConsent)
let offered = session.offer([.terminal], at: 7)
precondition(offered.offered == [.terminal])
precondition(offered.terminalConsent == ViewerTerminalConsent(phase: .offered))
precondition(HostViewerModeSession.terminalConsentList(offered, macName: "Mac", launchID: u()) != nil)

let request = ViewerModeRequest(generation: offered.generation, mode: .terminal, terminalConsent: 1)
guard let selection = session.begin(request, at: 7) else { fatalError("the exact offer must begin") }
precondition(selection.terminalRequest == request.generation)
precondition(!session.awaitingTerminalConsent(selection))

let pending = session.offer([.terminal], at: 7)
precondition(pending.terminalConsent?.phase == .pending)
precondition(pending.terminalConsent?.request == request.generation)
precondition(pending.generation != offered.generation)
precondition(session.publishes(pending))
precondition(HostViewerModeSession.terminalConsentList(pending, macName: "Mac", launchID: u()) != nil)
precondition(!session.approveTerminal(selection, at: 7, epoch: 5))   // no approval before the pending list went out
session.sentPending(pending)
precondition(session.awaitingTerminalConsent(selection))
precondition(!session.terminalWaitExpired)
precondition(!session.approveTerminal(selection, at: 8, epoch: 5))   // lock revision changed
precondition(session.approveTerminal(selection, at: 7, epoch: 5))

let granted = session.offer([.terminal], at: 7)
precondition(granted.active == .terminal)
precondition(granted.terminalConsent?.phase == .granted)
precondition(granted.terminalConsent?.request == request.generation)
guard let attachmentText = granted.terminalConsent?.attachment, let attachment = UUID(uuidString: attachmentText) else {
    fatalError("the grant must issue an attachment")
}
precondition(attachmentText != granted.generation)
precondition(session.publishes(granted))
precondition(HostViewerModeSession.terminalConsentList(granted, macName: "Mac", launchID: u()) != nil)
let selectionID = selection.id
precondition(session.terminalAttachmentMatches(attachment))
precondition(!session.terminalAttachmentMatches(UUID()))
precondition(!session.terminalFrameAdmitted(open(attachment), generation: selectionID, at: 7, epoch: 6))  // another epoch
precondition(!session.admitsTerminalAttachment(attachment, generation: selectionID, at: 7, epoch: 6))
precondition(session.terminalFrameAdmitted(open(attachment), generation: selectionID, at: 7, epoch: 5))
precondition(!session.terminalFrameAdmitted(open(attachment), generation: selectionID, at: 7, epoch: 5))  // exactly one
precondition(session.admitsTerminalAttachment(attachment, generation: selectionID, at: 7, epoch: 5))
precondition(!session.terminalAttachmentIsOpen)
precondition(!session.terminalFrameAdmitted(.init(id: attachment, command: .resize(columns: 72, rows: 20)),
                                            generation: selectionID, at: 7, epoch: 5))
precondition(!session.markTerminalOpen(UUID()))
precondition(session.markTerminalOpen(attachment))
precondition(!session.markTerminalOpen(attachment))
precondition(session.terminalAttachmentIsOpen)
precondition(!session.admitsTerminalAttachment(attachment, generation: selectionID, at: 7, epoch: 6))  // epoch still bound
precondition(session.terminalFrameAdmitted(.init(id: attachment, command: .input(Data([0x61]))),
                                          generation: selectionID, at: 7, epoch: 5))
precondition(!session.terminalFrameAdmitted(.init(id: UUID(), command: .input(Data([0x61]))),
                                           generation: selectionID, at: 7, epoch: 5))
precondition(!session.terminalFrameAdmitted(.init(id: attachment, command: .detach),
                                           generation: selectionID, at: 7, epoch: 5))
precondition(!session.terminalFrameAdmitted(.init(id: attachment, command: .start(session: UUID(), columns: 80, rows: 24)),
                                           generation: selectionID, at: 7, epoch: 5))
precondition(!session.terminalFrameAdmitted(open(attachment), generation: selectionID, at: 8, epoch: 5))
precondition(!session.admitsTerminalAttachment(attachment, generation: UUID(), at: 7, epoch: 5))

// MARK: Cancel before open: the matching close withdraws the grant, so the attachment can never open

let cancelSession = HostViewerModeSession(terminalConsent: 1)
let cancelOffer = cancelSession.offer([.terminal], at: 1)
guard let cancelSelection = cancelSession.begin(
    ViewerModeRequest(generation: cancelOffer.generation, mode: .terminal, terminalConsent: 1), at: 1
) else { fatalError("the exact offer must begin") }
cancelSession.sentPending(cancelSession.offer([.terminal], at: 1))
precondition(cancelSession.approveTerminal(cancelSelection, at: 1, epoch: 2))
let cancelGranted = cancelSession.offer([.terminal], at: 1)
guard let cancelText = cancelGranted.terminalConsent?.attachment, let cancelAttachment = UUID(uuidString: cancelText) else {
    fatalError("the grant must issue an attachment")
}
// A close of another attachment is not a withdrawal and does not open.
precondition(!cancelSession.terminalFrameAdmitted(.init(id: UUID(), command: .close),
                                                 generation: cancelSelection.id, at: 1, epoch: 2))
precondition(cancelSession.terminalFrameAdmitted(.init(id: cancelAttachment, command: .close),
                                                 generation: cancelSelection.id, at: 1, epoch: 2))
precondition(!cancelSession.terminalFrameAdmitted(open(cancelAttachment),
                                                  generation: cancelSelection.id, at: 1, epoch: 2))
precondition(!cancelSession.terminalAttachmentMatches(cancelAttachment))

// MARK: A dropped publication cannot hold the slot, and no approval precedes the pending list

let handoff = HostViewerModeSession(terminalConsent: 1)
let handoffOffer = handoff.offer([.terminal], at: 1)
guard let handoffSelection = handoff.begin(
    ViewerModeRequest(generation: handoffOffer.generation, mode: .terminal, terminalConsent: 1), at: 1
) else { fatalError("the exact offer must begin") }
let handoffPending = handoff.offer([.terminal], at: 1)
precondition(handoff.terminalHandoffLive && !handoff.approveTerminal(handoffSelection, at: 1, epoch: 0))
handoff.publicationDropped(handoffPending)
precondition(!handoff.terminalHandoffLive)
handoff.sentPending(handoffPending)
precondition(handoff.terminalHandoffLive)

// MARK: Failure: no legacy Terminal elevation, no stale or mixed request

let legacy = HostViewerModeSession(terminalConsent: 1)
let legacyOffer = legacy.offer([.terminal], at: 1)
precondition(legacy.begin(ViewerModeRequest(generation: legacyOffer.generation, mode: .terminal), at: 1) == nil)
precondition(legacy.begin(ViewerModeRequest(generation: legacyOffer.generation, mode: .terminal,
                                            terminalConsent: 2), at: 1) == nil)
precondition(legacy.begin(ViewerModeRequest(generation: legacyOffer.generation, mode: .terminal,
                                            display: u(), terminalConsent: 1), at: 1) == nil)
precondition(legacy.begin(ViewerModeRequest(generation: u(), mode: .terminal,
                                            terminalConsent: 1), at: 1) == nil)
precondition(legacy.begin(ViewerModeRequest(generation: legacyOffer.generation, mode: .terminal,
                                            terminalConsent: 1), at: 2) == nil)

let other = HostViewerModeSession(terminalConsent: 1)
let otherOffer = other.offer([.terminal], at: 3)
guard let otherSelection = other.begin(ViewerModeRequest(generation: otherOffer.generation, mode: .terminal,
                                                         terminalConsent: 1), at: 3) else {
    fatalError("the second exact offer must begin")
}
let otherPending = other.offer([.terminal], at: 3)
other.sentPending(otherPending)
precondition(!other.approveTerminal(otherSelection, at: 4, epoch: 0))

// A session that did not negotiate the marker cannot take the consent request at all.
let plain = HostViewerModeSession()
let plainOffer = plain.offer([.terminal], at: 1)
precondition(plain.begin(ViewerModeRequest(generation: plainOffer.generation, mode: .terminal,
                                           terminalConsent: 1), at: 1) == nil)

// A withdrawn offer clears a grant: nothing of it survives a republish.
let withdraw = HostViewerModeSession(terminalConsent: 1)
let withdrawOffer = withdraw.offer([.terminal], at: 1)
guard let withdrawSelection = withdraw.begin(
    ViewerModeRequest(generation: withdrawOffer.generation, mode: .terminal, terminalConsent: 1), at: 1
) else { fatalError("the exact offer must begin") }
withdraw.sentPending(withdraw.offer([.terminal], at: 1))
precondition(withdraw.approveTerminal(withdrawSelection, at: 1, epoch: 0))
let withdrawGranted = withdraw.offer([.terminal], at: 1)
guard let withdrawText = withdrawGranted.terminalConsent?.attachment, let withdrawAttachment = UUID(uuidString: withdrawText) else {
    fatalError("the grant must issue an attachment")
}
_ = withdraw.offer([], at: 1)
precondition(!withdraw.terminalFrameAdmitted(open(withdrawAttachment), generation: withdrawSelection.id, at: 1, epoch: 0))

print("terminal-consent: ok")
