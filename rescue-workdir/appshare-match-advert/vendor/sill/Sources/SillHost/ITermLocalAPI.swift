import AppKit
import Carbon

public enum ITermAutomation {
    static let bundleIdentifier = "com.googlecode.iterm2"
    fileprivate static let suite: AEEventClass = 0x4974726d       // Itrm
    fileprivate static let requestCookie: AEEventID = 0x7271636b  // rqck

    /// The local Mac setup command may request consent. Neither path sends an Apple event.
    public static func permissionStatus(requestConsent: Bool = false) -> OSStatus? {
        let processes = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        guard processes.count == 1, let process = processes.first, !process.isTerminated else { return nil }
        return permission(to: NSAppleEventDescriptor(processIdentifier: process.processIdentifier), askPermission: requestConsent)
    }

    fileprivate static func permission(to process: NSAppleEventDescriptor, askPermission: Bool) -> OSStatus {
        guard let descriptor = process.aeDesc else { return OSStatus(errAEUnknownAddressType) }
        return AEDeterminePermissionToAutomateTarget(descriptor, suite, requestCookie, askPermission)
    }
}

/// The subset of iTerm2's public API needed for a window-bound keyboard. The WebSocket is
/// opened once, to the selected running process, and is never reconnected in this grant.
final class ITermLocalAPI {
    struct Target: Equatable {
        let window: String
        let tab: String
        let session: String
    }

    // See iTerm2 proto/api.proto for ClientOriginatedMessage and ServerOriginatedMessage.
    private enum Request: Int {
        case transaction = 102
        case list = 106
        case send = 107
        case menuItem = 121
    }

    private let socket: ITermWebSocket
    private let process: NSAppleEventDescriptor
    private var requestID: UInt64 = 0

    init?(pid: pid_t, askPermission: Bool) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = home.appendingPathComponent("Library/Application Support/iTerm2/private/socket").path
        let process = NSAppleEventDescriptor(processIdentifier: pid)
        guard let socket = ITermWebSocket(path: path, peerPID: pid),
              let cookie = Self.cookie(process: process, askPermission: askPermission),
              socket.upgrade(cookie: cookie) else { return nil }
        self.socket = socket
        self.process = process
    }

    func binding(windowID: CGWindowID) -> ITermBinding<(Target, ITermTTY)> {
        ITermBinding.classify(windowID: windowID, terminalWindowIDs: terminalWindowIDs(),
                              secureInput: IsSecureEventInputEnabled) {
            guard let session = session(in: windowID),
                  let terminal = sessionProperty(0x53747479, in: windowID),  // Stty: tty
                  let tty = ITermTTY(path: terminal), tty.acceptsInput,
                  self.session(in: windowID) == session,
                  let target = target(session: session),
                  secureKeyboardEntryIsOff(), !IsSecureEventInputEnabled() else { return nil }
            return (target, tty)
        }
    }

    private func terminalWindowIDs() -> Set<CGWindowID>? {
        guard let specifier = Self.terminalWindowIDsSpecifier() else { return nil }
        return Self.terminalWindowIDs(from: get(specifier))
    }

    static func terminalWindowIDsSpecifier() -> NSAppleEventDescriptor? {
        // iTerm2 exposes only its terminal windows in the scripting window collection.
        // Its ID property is the CG window number.
        var all = OSType(kAEAll)
        guard let ordinal = NSAppleEventDescriptor(descriptorType: typeAbsoluteOrdinal, bytes: &all,
                                                   length: MemoryLayout<OSType>.size),
              let windows = specifier(classCode: cWindow, container: .null(),
                                      form: OSType(formAbsolutePosition), data: ordinal) else { return nil }
        return property(0x49442020, of: windows)  // 'ID  '
    }

    static func terminalWindowIDs(from reply: NSAppleEventDescriptor?) -> Set<CGWindowID>? {
        guard let reply, reply.paramDescriptor(forKeyword: keyErrorNumber) == nil,
              let list = reply.paramDescriptor(forKeyword: keyDirectObject),
              list.descriptorType == typeAEList else { return nil }
        var ids: Set<CGWindowID> = []
        for index in 0..<list.numberOfItems {
            guard let entry = list.atIndex(index + 1), entry.descriptorType == typeSInt32,
                  let id = CGWindowID(exactly: entry.int32Value), id != 0,
                  ids.insert(id).inserted else { return nil }
        }
        return ids
    }

    private func target(session: String) -> Target? {
        guard let response = rpc(.list),
              let target = try? Self.target(in: response, session: session) else { return nil }
        return target
    }

    func close() { socket.invalidate() }

    func send(_ text: String, to target: Target, in windowID: CGWindowID, tty: ITermTTY,
              fence: ITermInputFence, extrasEpoch: UInt64? = nil) -> Bool {
        guard session(in: windowID) == target.session, fence.isActive else { return false }
        // iTerm2 freezes its UI in a transaction. The pane cannot move to another window
        // or become hidden between the membership check and the write.
        guard Self.ok(rpc(.transaction, Proto.number(1, 1))) else { return false }
        let result: Bool
        if self.target(session: target.session) == target, secureKeyboardEntryIsOff(),
           !IsSecureEventInputEnabled(), tty.acceptsInput {
            var skipped = false
            let reply = rpc(.send, Proto.sendText(session: target.session, text: text), fence: fence,
                            extrasEpoch: extrasEpoch, onSkip: { skipped = true })
            // Skipped means no bytes were written. The transaction can end normally and ordinary
            // terminal input remains available. A missing reply after a write is still a failure.
            result = skipped || Self.ok(reply)
        } else {
            result = false
        }
        return Self.ok(rpc(.transaction, Proto.number(1, 0))) && result
    }

    private func secureKeyboardEntryIsOff() -> Bool {
        // query_only. iTerm suspends OS secure event input when it loses focus, even
        // if the user has explicitly enabled its Secure Keyboard Entry setting.
        let request = Proto.bytes(1, Data("Secure Keyboard Entry".utf8)) + Proto.number(2, 1)
        guard let response = rpc(.menuItem, request),
              let fields = try? Proto.fields(response) else { return false }
        return fields.numbers(1) == [0] && fields.numbers(2) == [0]
    }

    private func rpc(_ request: Request, _ argument: Data = Data(), fence: ITermInputFence? = nil,
                     extrasEpoch: UInt64? = nil, onSkip: (() -> Void)? = nil) -> Data? {
        requestID += 1
        let message = Proto.number(1, requestID) + Proto.bytes(request.rawValue, argument)
        var skipped = false
        let exchange = socket.exchange(message, fence: fence, extrasEpoch: extrasEpoch, onSkip: { skipped = true })
        if skipped {
            onSkip?()
            return nil
        }
        guard let reply = exchange,
              let fields = try? Proto.fields(reply),
              fields.numbers(1) == [requestID],
              fields.data(2).isEmpty, let response = fields.onlyData(request.rawValue) else {
            socket.invalidate()
            return nil
        }
        return response
    }

    private static func ok(_ response: Data?) -> Bool {
        guard let response, let fields = try? Proto.fields(response) else { return false }
        return fields.numbers(1) == [0] || (fields.isEmpty && response.isEmpty)
    }

    // This limited API has no mode for asking the target to raise a window. Apple's
    // permission prompt is requested only from explicit local setup, when the caller opts in.
    private static func cookie(process: NSAppleEventDescriptor, askPermission: Bool) -> String? {
        guard ITermAutomation.permission(to: process, askPermission: askPermission) == noErr else {
            return nil
        }
        let event = NSAppleEventDescriptor(eventClass: ITermAutomation.suite, eventID: ITermAutomation.requestCookie,
                                           targetDescriptor: process,
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 1),
              reply.paramDescriptor(forKeyword: keyErrorNumber) == nil,
              let cookie = reply.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              (1...128).contains(cookie.utf8.count),
              cookie.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { return nil }
        return cookie
    }

    private func session(in windowID: CGWindowID) -> String? {
        guard let value = sessionProperty(0x556e6971, in: windowID),  // Uniq: unique ID
              UUID(uuidString: value) != nil else { return nil }
        return value
    }

    private func sessionProperty(_ code: OSType, in windowID: CGWindowID) -> String? {
        // iTerm’s AppleScript ID is the CG window number. Its WebSocket Window.number
        // is iTerm's own sequence number, so cross the APIs with the session UUID.
        guard let number = Int32(exactly: windowID),
              let window = Self.specifier(classCode: cWindow, container: .null(), form: OSType(formUniqueID),
                                          data: NSAppleEventDescriptor(int32: number)),
              let session = Self.property(0x5763736e, of: window),  // Wcsn: current session
              let property = Self.property(code, of: session) else { return nil }
        guard let reply = get(property), reply.paramDescriptor(forKeyword: keyErrorNumber) == nil else { return nil }
        return reply.paramDescriptor(forKeyword: keyDirectObject)?.stringValue
    }

    private func get(_ property: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(eventClass: kAECoreSuite, eventID: kAEGetData,
                                           targetDescriptor: process, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(property, forKeyword: keyDirectObject)
        return try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 0.15)
    }

    private static func property(_ code: OSType, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        specifier(classCode: cProperty, container: container, form: OSType(formPropertyID),
                  data: NSAppleEventDescriptor(typeCode: code))
    }

    private static func specifier(classCode: OSType, container: NSAppleEventDescriptor, form: OSType,
                                  data: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        guard var container = container.aeDesc?.pointee, var data = data.aeDesc?.pointee else { return nil }
        var result = AEDesc()
        guard CreateObjSpecifier(classCode, &container, form, &data, false, &result) == noErr else { return nil }
        return NSAppleEventDescriptor(aeDescNoCopy: &result)
    }

    static func target(in response: Data, session: String) throws -> Target? {
        let windows = try Proto.fields(response).data(1).map(Proto.fields)
        var matches: [Target] = []
        for window in windows {
            guard let windowUUID = window.text(2), let tabID = window.text(5) else { continue }
            let tabs = try window.data(1).map(Proto.fields).filter { $0.text(2) == tabID }
            guard tabs.count == 1, let tab = tabs.first, tab.text(7) == session,
                  tab.data(4).isEmpty || tab.text(4) == "-1",
                  tab.data(5).isEmpty, let root = tab.onlyData(3),
                  try sessionOccurrences(session, in: root, depth: 0) == 1 else { continue }
            matches.append(Target(window: windowUUID, tab: tabID, session: session))
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func sessionOccurrences(_ sessionID: String, in node: Data, depth: Int) throws -> Int {
        guard depth < 32 else { throw Proto.Invalid.message }
        var matches = 0
        for link in try Proto.fields(node).data(2).map(Proto.fields) {
            switch (link.onlyData(1), link.onlyData(2)) {
            case (.some(let session), nil):
                let summary = try Proto.fields(session)
                if summary.text(1) == sessionID, summary.onlyData(2) != nil { matches += 1 }
            case (nil, .some(let child)):
                matches += try sessionOccurrences(sessionID, in: child, depth: depth + 1)
            default:
                throw Proto.Invalid.message
            }
        }
        return matches
    }

    enum Proto {
        enum Invalid: Error { case message }

        struct Fields {
            fileprivate var values: [Int: [Value]] = [:]
            var isEmpty: Bool { values.isEmpty }

            func numbers(_ field: Int) -> [UInt64] {
                values[field, default: []].compactMap { if case .number(let n) = $0 { return n }; return nil }
            }

            func data(_ field: Int) -> [Data] {
                values[field, default: []].compactMap { if case .bytes(let d) = $0 { return d }; return nil }
            }

            func onlyData(_ field: Int) -> Data? {
                guard values[field]?.count == 1 else { return nil }
                return data(field).first
            }

            func text(_ field: Int) -> String? {
                guard let data = onlyData(field), (1...128).contains(data.count) else { return nil }
                return String(data: data, encoding: .utf8)
            }
        }

        fileprivate enum Value {
            case number(UInt64)
            case bytes(Data)
        }

        static func fields(_ message: Data) throws -> Fields {
            let bytes = Array(message)
            var fields = Fields()
            var index = 0
            func readVarint() throws -> UInt64 {
                var number: UInt64 = 0
                for shift in stride(from: 0, to: 64, by: 7) {
                    guard index < bytes.count else { throw Invalid.message }
                    let byte = bytes[index]
                    index += 1
                    guard shift != 63 || byte <= 1 else { throw Invalid.message }
                    number |= UInt64(byte & 0x7f) << shift
                    if byte & 0x80 == 0 { return number }
                }
                throw Invalid.message
            }
            func skip(_ size: UInt64) throws -> Range<Int> {
                guard size <= UInt64(bytes.count - index) else { throw Invalid.message }
                let start = index
                index += Int(size)
                return start..<index
            }
            while index < bytes.count {
                let tag = try readVarint()
                let field = Int(tag >> 3)
                guard field > 0, field < (1 << 29) else { throw Invalid.message }
                switch tag & 7 {
                case 0:
                    fields.values[field, default: []].append(.number(try readVarint()))
                case 1:
                    _ = try skip(8)
                case 2:
                    let size = try readVarint()
                    let span = try skip(size)
                    fields.values[field, default: []].append(.bytes(Data(bytes[span])))
                case 5:
                    _ = try skip(4)
                default:
                    throw Invalid.message
                }
            }
            return fields
        }

        static func sendText(session: String, text: String) -> Data {
            // Field 3 is suppress_broadcast. AppleScript write can broadcast to other panes.
            bytes(1, Data(session.utf8)) + bytes(2, Data(text.utf8)) + number(3, 1)
        }

        static func bytes(_ field: Int, _ value: Data) -> Data {
            varint(UInt64(field << 3 | 2)) + varint(UInt64(value.count)) + value
        }

        static func number(_ field: Int, _ value: UInt64) -> Data {
            varint(UInt64(field << 3)) + varint(value)
        }

        private static func varint(_ number: UInt64) -> Data {
            var output = Data()
            var value = number
            while value >= 128 {
                output.append(UInt8(value & 0x7f) | 0x80)
                value >>= 7
            }
            output.append(UInt8(value))
            return output
        }
    }
}
