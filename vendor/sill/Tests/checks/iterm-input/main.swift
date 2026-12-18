import AppKit
import Carbon
import Darwin
import Foundation
import StreamProtocol

typealias Proto = ITermLocalAPI.Proto
let session = "1AEDF04A-8D42-4325-A47B-D311F515C559"
let other = "AE0CFDBE-C566-4AD1-A740-2E24C0559E1C"

func field(_ number: Int, _ text: String) -> Data { Proto.bytes(number, Data(text.utf8)) }

func window(id: String, active: String = session, tiled: String = session) -> Data {
    let summary = field(1, tiled) + Proto.bytes(2, Data())
    let node = Proto.bytes(2, Proto.bytes(1, summary))
    let tab = field(2, "5") + Proto.bytes(3, node) + field(4, "-1") + field(7, active)
    let window = Proto.bytes(1, tab) + field(2, id) + field(5, "5")
    return Proto.bytes(1, window)
}

func windowReply(_ entries: [NSAppleEventDescriptor], error: Int32? = nil) -> NSAppleEventDescriptor {
    let reply = NSAppleEventDescriptor(eventClass: kAECoreSuite, eventID: kAEGetData,
                                       targetDescriptor: .null(), returnID: AEReturnID(kAutoGenerateReturnID),
                                       transactionID: AETransactionID(kAnyTransactionID))
    let list = NSAppleEventDescriptor.list()
    for (index, entry) in entries.enumerated() { list.insert(entry, at: index + 1) }
    reply.setParam(list, forKeyword: keyDirectObject)
    if let error { reply.setParam(.init(int32: error), forKeyword: keyErrorNumber) }
    return reply
}

func resolve(_ reply: NSAppleEventDescriptor?, secureInput: Bool = false, binding: String? = "session") -> ITermBinding<String> {
    ITermBinding.classify(windowID: 42, terminalWindowIDs: ITermLocalAPI.terminalWindowIDs(from: reply),
                          secureInput: { secureInput }) { binding }
}

func unavailable(_ result: ITermBinding<String>) -> Bool {
    if case .unavailable = result { return true }
    return false
}

let idSpecifier = ITermLocalAPI.terminalWindowIDsSpecifier()
precondition(idSpecifier?.descriptorType == typeObjectSpecifier)
let idRecord = idSpecifier?.coerce(toDescriptorType: typeAERecord)
let windowsRecord = idRecord?.paramDescriptor(forKeyword: AEKeyword(keyAEContainer))?.coerce(toDescriptorType: typeAERecord)
let ordinal = windowsRecord?.paramDescriptor(forKeyword: AEKeyword(keyAEKeyData))
precondition(ordinal?.descriptorType == typeAbsoluteOrdinal, "the window list uses the all-windows ordinal")
let terminalWindows = windowReply([.init(int32: 42)])
let nonTerminalWindows = windowReply([.init(int32: 7)])
precondition(unavailable(resolve(nil)), "API failure or a thrown AppleEvent leaves the window kind unknown")
for error in [errAETimeout, errAEEventNotPermitted] {
    precondition(unavailable(resolve(windowReply([.init(int32: 7)], error: Int32(error)))))
}
precondition(unavailable(resolve(windowReply([.init(string: "42")]))), "malformed IDs leave the window kind unknown")
let notAList = windowReply([])
notAList.setParam(.init(string: "42"), forKeyword: keyDirectObject)
precondition(unavailable(resolve(notAList)), "a non-list reply leaves the window kind unknown")
precondition(unavailable(resolve(terminalWindows, secureInput: true)))
precondition(unavailable(resolve(terminalWindows, binding: nil)))
precondition(resolve(terminalWindows).input == "session")
if case .nonTerminalWindow = resolve(nonTerminalWindows, secureInput: true) {} else {
    preconditionFailure("a successful list proves the window kind before the Secure Input gate")
}
print("iTerm binding classification and request: 10 checks, 0 failed")

let printed = "é العربية 👩🏾‍💻 ; % \" \\"
precondition(ITermSessionInput.terminalInput(.text(printed)) == printed)
for text in ["", "\n", "before\rafter", "command\t", "\u{1b}[201~", "a\u{9b}b", "a\u{2028}b", "a\u{202e}b"] {
    precondition(ITermSessionInput.terminalInput(.text(text)) == nil)
}
precondition(ITermSessionInput.terminalInput(.text(String(repeating: "a", count: 8193))) == nil)
let ctrl = CGEventFlags.maskControl.rawValue
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x28, down: true, modifiers: 0)) == "\r")
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x06, down: true, modifiers: ctrl)) == "\u{3}")
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x07, down: true, modifiers: ctrl)) == "\u{4}")
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x4e, down: true, modifiers: 0)) == "\u{1b}[6~")
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x28, down: false, modifiers: 0)) == nil)
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x2c, down: true, modifiers: 0)) == " ")
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x2c, down: false, modifiers: 0)) == nil)
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x04, down: true, modifiers: 0)) == nil)
let ctrlB = InputEvent.key(hidUsage: 0x05, down: true, modifiers: ctrl)
precondition(ITermSessionInput.terminalInput(ctrlB) == nil)
precondition(ITermSessionInput.terminalInput(ctrlB, keyExtras: true) == "\u{02}")
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x0d, down: true, modifiers: ctrl), keyExtras: true) == nil)
precondition(ITermSessionInput.terminalInput(.key(hidUsage: 0x10, down: true, modifiers: ctrl), keyExtras: true) == nil)
precondition(ITermSessionInput.terminalInput(.text("\u{02}%"), keyExtras: true) == nil)
let shortcuts: [(TerminalShortcut, String)] = [(.tmuxSplitHorizontal, "\u{02}%"),
                                               (.tmuxSplitVertical, "\u{02}\""), (.tmuxNextPane, "\u{02}o")]
for (shortcut, value) in shortcuts {
    let json = Data("""
        {"terminalShortcut":{"_0":"\(shortcut.rawValue)"}}
        """.utf8)
    let event = try JSONDecoder().decode(InputEvent.self, from: json)
    precondition(event == .terminalShortcut(shortcut))
    precondition(ITermSessionInput.terminalInput(event) == nil)
    precondition(ITermSessionInput.terminalInput(event, keyExtras: true) == value)
}

let catalog = window(id: "wrong", active: other, tiled: other) + window(id: "selected")
let target = try ITermLocalAPI.target(in: catalog, session: session)
precondition(target == .init(window: "selected", tab: "5", session: session))
let ambiguous = try ITermLocalAPI.target(in: window(id: "first") + window(id: "second"), session: session)
precondition(ambiguous == nil)
let changed = try ITermLocalAPI.target(in: window(id: "selected", active: other), session: session)
precondition(changed == nil)

func repeatedWindow(id: String) -> Data {
    let summary = field(1, session) + Proto.bytes(2, Data())
    let node = Proto.bytes(2, Proto.bytes(1, summary)) + Proto.bytes(2, Proto.bytes(1, summary))
    let tab = field(2, "5") + Proto.bytes(3, node) + field(4, "-1") + field(7, session)
    return Proto.bytes(1, Proto.bytes(1, tab) + field(2, id) + field(5, "5"))
}

let repeated = try ITermLocalAPI.target(in: repeatedWindow(id: "repeated"), session: session)
precondition(repeated == nil, "a session counted twice in one tab leaves the target unknown")

var master: Int32 = -1
var slave: Int32 = -1
precondition(openpty(&master, &slave, nil, nil, nil) == 0)
var attributes = termios()
precondition(tcgetattr(slave, &attributes) == 0)
let tty = ITermTTY(path: String(cString: ttyname(slave)))
attributes.c_lflag |= tcflag_t(ICANON | ECHO)
precondition(tcsetattr(slave, TCSANOW, &attributes) == 0)
precondition(tty?.acceptsInput == true)
attributes.c_lflag &= ~tcflag_t(ECHO)
precondition(tcsetattr(slave, TCSANOW, &attributes) == 0)
precondition(tty?.acceptsInput == false)
attributes.c_lflag &= ~tcflag_t(ICANON)
precondition(tcsetattr(slave, TCSANOW, &attributes) == 0)
precondition(tty?.acceptsInput == true)
close(slave)
close(master)

let args = CommandLine.arguments
let path = args[1]
let peer = pid_t(args[2])!
let wrongPeer = ITermWebSocket(path: path, peerPID: peer + 1)
precondition(wrongPeer == nil)
guard let socket = ITermWebSocket(path: path, peerPID: peer) else { fatalError("Unix socket peer check failed") }
precondition(socket.upgrade(cookie: "fixture-cookie"), "WebSocket upgrade failed")
let fence = ITermInputFence()
for _ in 0..<16 { precondition(fence.reserve()) }
precondition(!fence.reserve())
for _ in 0..<16 { fence.finish() }
let enter = InputEvent.key(hidUsage: 0x28, down: true, modifiers: 0)
var delivered = [String]()
func write(_ event: InputEvent) {
    guard let text = ITermSessionInput.terminalInput(event, keyExtras: true) else { return }
    let request = Proto.sendText(session: session, text: text)
    if let reply = socket.exchange(request, fence: fence) {
        precondition(reply == request)
        delivered.append(text)
    }
}

ITermSessionInput.routeDuringRefit(.text(printed), windowIsLive: true, apply: write, invalidate: { fence.revoke() })
write(enter) // Once the picture has finished refitting.
for (shortcut, _) in shortcuts { write(.terminalShortcut(shortcut)) }
let expected = [printed, "\r"] + shortcuts.map(\.1)
precondition(delivered == expected)

let staleExtras = fence.extrasEpoch!
precondition(fence.allowsExtras(staleExtras))
precondition(fence.setFieldInputActive(true))
precondition(fence.extrasEpoch == nil && !fence.allowsExtras(staleExtras))
let nextPane = Proto.sendText(session: session, text: "\u{02}o")
var skipped = false
precondition(socket.exchange(nextPane, fence: fence, extrasEpoch: staleExtras, onSkip: { skipped = true }) == nil)
precondition(skipped)
precondition(fence.setFieldInputActive(false))
precondition(fence.extrasEpoch != staleExtras && !fence.allowsExtras(staleExtras))
skipped = false
precondition(socket.exchange(nextPane, fence: fence, extrasEpoch: staleExtras, onSkip: { skipped = true }) == nil)
precondition(skipped)
write(.text("after field"))
write(.key(hidUsage: 0x2c, down: true, modifiers: 0))
write(.key(hidUsage: 0x2c, down: false, modifiers: 0))
let afterField = expected + ["after field", " "]
precondition(delivered == afterField)

ITermSessionInput.routeDuringRefit(.pointer(.leftUp, x: 0.5, y: 0.5), windowIsLive: { fatalError("geometry consulted") }(),
                                  apply: { _ in fatalError("pointer forwarded") }, invalidate: { fatalError("pointer revoked keyboard") })
ITermSessionInput.routeDuringRefit(.text("Unavailable window"), windowIsLive: false, apply: write, invalidate: { fence.revoke() })
write(enter)
write(.terminalShortcut(.tmuxNextPane))
precondition(delivered == afterField)
precondition(!fence.reserve())
socket.invalidate()
print("iTerm input checks passed")
