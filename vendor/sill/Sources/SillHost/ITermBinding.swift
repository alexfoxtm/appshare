enum ITermBinding<Input> {
    case bound(Input)
    case nonTerminalWindow
    case unavailable

    static func classify(windowID: UInt32, terminalWindowIDs: Set<UInt32>?,
                         secureInput: () -> Bool, bind: () -> Input?) -> Self {
        guard let terminalWindowIDs else { return .unavailable }
        guard terminalWindowIDs.contains(windowID) else { return .nonTerminalWindow }
        guard !secureInput(), let input = bind() else { return .unavailable }
        return .bound(input)
    }

    var input: Input? {
        if case .bound(let input) = self { return input }
        return nil
    }

    func map<NewInput>(_ transform: (Input) -> NewInput) -> ITermBinding<NewInput> {
        switch self {
        case .bound(let input): return .bound(transform(input))
        case .nonTerminalWindow: return .nonTerminalWindow
        case .unavailable: return .unavailable
        }
    }

    func blocksGrant(askPermission: Bool, hadTerminalInput: Bool) -> Bool {
        switch self {
        case .bound: return false
        case .nonTerminalWindow: return askPermission
        case .unavailable: return askPermission || hadTerminalInput
        }
    }

    func note(controlNote: String?, unavailableNote: String) -> String? {
        if case .unavailable = self { return unavailableNote }
        return controlNote
    }

    func feedback(supportsUnavailable: Bool) -> Int? {
        switch self {
        case .bound: return 1
        case .nonTerminalWindow: return nil
        case .unavailable: return supportsUnavailable ? 0 : nil
        }
    }
}
