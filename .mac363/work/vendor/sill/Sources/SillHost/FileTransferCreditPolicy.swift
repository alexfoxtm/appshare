import Foundation
import StreamProtocol

/// Structured outcome of a host → device file transfer send request in `StreamServer`.
enum FileTransferSendResult: Equatable, Sendable {
    case sent
    case disconnected
    case revoked
    case locked
    case backgroundPaused
    case cancelled
    case policyRefused
}

/// Pure credit-aware pacing policy for Mac → device file transfer on `ViewerCredit` peers.
///
/// Keeps file chunks bounded to safe headroom behind live video and audio (never pushing 256 KiB
/// into a ~100 KiB media window), defers behind active media priority without reporting temporary
/// credit pressure as a disconnect, and preserves full throughput on non-credit or large-window
/// idle links.
enum FileTransferCreditPolicy {
    /// A scoped stream can hold media priority only on the connection receiving its picture.
    static func isStreaming(streaming: Bool, scoped: Bool, isRecipient: Bool) -> Bool {
        streaming && (!scoped || isRecipient)
    }

    /// Minimum chunk payload size (4000 B + 59 B wire overhead = 4059 B <= 4096 B, half of ViewerCredit's 8 KiB floor).
    static let minChunkPayload = 4_000
    /// Framing overhead per wire chunk: StreamMessage header (14) + FileTransfer chunk header (45).
    static let chunkWireOverhead = StreamMessage.headerLength + FileTransfer.chunkHeaderBytes
    /// Hard safety ceiling on bytes queued per client awaiting ViewerCredit headroom.
    static let maxQueuedBytes = Int(FileTransfer.maxWindowBytes) + 8 * chunkWireOverhead

    struct Allowance: Equatable, Sendable {
        /// Maximum wire bytes of ViewerCredit window file traffic may occupy (nil for non-credit peers).
        let headroomBytes: Int?
        /// Maximum in-flight file payload bytes the sender should pipeline ahead of acknowledgements.
        let windowBytes: UInt64
        /// Maximum file payload bytes per chunk so each chunk fits inside headroom without indivisible overflow.
        let chunkPayloadBytes: Int
    }

    enum SendGate: Equatable, Sendable {
        /// Safe to hand to the connection now and record in `ViewerCredit.handed`.
        case sendNow
        /// Temporary credit or media-priority pressure: hold queued and drain when credit/media frees up.
        case deferForCredit
    }

    static func allowance(credit: ViewerCredit?, bitrate: Int, streaming: Bool) -> Allowance {
        guard let credit else {
            return Allowance(
                headroomBytes: nil,
                windowBytes: FileTransfer.maxWindowBytes,
                chunkPayloadBytes: FileTransfer.chunkSize
            )
        }
        let budget = credit.budget(bitrate: bitrate)
        let minHeadroom = minChunkPayload + chunkWireOverhead
        let rawHeadroom: Int
        if streaming {
            // Live video and audio keep 2/3 of the media window (at least 1/2 even at the 8 KiB floor).
            rawHeadroom = min(budget / 2, max(minHeadroom, budget / 3))
        } else if !credit.away && credit.minimumRTT <= 0.035 {
            // Confirmed idle LAN leaves 1/4 of the window free for control/pings and instant stream start.
            rawHeadroom = (budget * 3) / 4
        } else {
            // Idle away or higher-RTT link leaves half the window free for control/pings and stream start.
            rawHeadroom = budget / 2
        }
        let headroom = min(Int(FileTransfer.maxWindowBytes), max(minHeadroom, min(budget, rawHeadroom)))
        let maxHeaders = max(1, min(4, (headroom / (FileTransfer.chunkSize + chunkWireOverhead)) + 1))
        let payloadBudget = max(minChunkPayload, headroom - maxHeaders * chunkWireOverhead)
        let maxChunk = min(FileTransfer.chunkSize, payloadBudget)
        let maxWindow = min(FileTransfer.maxWindowBytes, UInt64(payloadBudget))
        return Allowance(headroomBytes: headroom, windowBytes: maxWindow, chunkPayloadBytes: maxChunk)
    }

    static func gate(
        wireBytes: Int,
        credit: ViewerCredit?,
        bitrate: Int,
        streaming: Bool,
        mediaPriorityBusy: Bool
    ) -> SendGate {
        guard let credit else { return .sendNow }
        guard credit.confirmed else { return .deferForCredit }
        if streaming && mediaPriorityBusy { return .deferForCredit }
        let budget = credit.budget(bitrate: bitrate)
        let fileHeadroom = allowance(credit: credit, bitrate: bitrate, streaming: streaming).headroomBytes
            ?? Int(FileTransfer.maxWindowBytes)
        // The sender already caps outstanding file payload. Leave room in the admission
        // limit for media and keep-alives so a full chunk doesn't need an empty wire.
        let limit = fileHeadroom + (budget - fileHeadroom) / 2
        if wireBytes <= limit {
            return credit.pending + wireBytes <= limit ? .sendNow : .deferForCredit
        }
        // A chunk already built before the window shrank waits for an empty wire so it cannot stall forever.
        return credit.pending == 0 ? .sendNow : .deferForCredit
    }
}
