import Foundation
import Network

// A local wire sink. NWConnection identities are real, but neither connection is started.
struct ScopedRecipientChoice {
    let connection: NWConnection
    var id: ObjectIdentifier { ObjectIdentifier(connection) }
}

@MainActor
final class StreamServer {
    private(set) var offer: FileTransfer.Offer?

    func sendFileTransfer(_ message: FileTransfer.Message, to connection: NWConnection,
                          live: @escaping @Sendable () -> Bool = { true },
                          completion: (@Sendable (FileTransferSendResult) -> Void)? = nil) {
        if live(), case .offer(let value) = message { offer = value }
        completion?(.sent)
    }

    func fileTransferAllowance(for connection: NWConnection) -> FileTransferCreditPolicy.Allowance {
        FileTransferCreditPolicy.allowance(credit: nil, bitrate: 15_000_000, streaming: false)
    }
}
