import Foundation
import Network
import StreamProtocol

@MainActor final class StreamServer {
    enum TerminalSend { case sent, deferred, closed }
    var sent: [MacTerminal.Frame] = []
    var sendFences: [UUID: @Sendable () -> Bool] = [:]

    func sendMacTerminal(_ frame: MacTerminal.Frame, to connection: NWConnection,
                         live: @escaping @Sendable () -> Bool) async -> TerminalSend {
        guard live() else { return .closed }
        precondition(frame.encoded() != nil)
        sent.append(frame)
        sendFences[frame.id] = live
        return .sent
    }

    func sendMacTerminalEnded(_ reason: MacTerminal.EndReason, id: UUID, to connection: NWConnection) {
        sent.append(.init(id: id, command: .ended(reason)))
    }

    func commands(_ id: UUID) -> [MacTerminal.Command] {
        sent.filter { $0.id == id }.map(\.command)
    }
}
