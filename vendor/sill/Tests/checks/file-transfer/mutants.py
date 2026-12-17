"""FileTransfer mutants (Sources/SillHost/FileTransferCreditPolicy.swift, Sources/SillHost/FramePacing.swift,
Sources/StreamProtocol/FileTransfer.swift, Sources/SillHost/FileTransferSender.swift,
Sources/StreamProtocol/FileTransferIO.swift): each changes the rule in one place, must compile and make
file-transfer/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
P = "Sources/SillHost/FileTransferCreditPolicy.swift"
C = "Sources/SillHost/FramePacing.swift"
F = "Sources/StreamProtocol/FileTransfer.swift"
S = "Sources/SillHost/FileTransferSender.swift"
IO = "Sources/StreamProtocol/FileTransferIO.swift"
M = [
    # The credit allowance.
    ("a non-credit peer gets a headroom", P, "                headroomBytes: nil,", "                headroomBytes: 0,"),
    ("a scoped non-recipient keeps media priority", P, "        streaming && (!scoped || isRecipient)",
     "        streaming"),
    ("streaming takes half the window", P, "            rawHeadroom = min(budget / 2, max(minHeadroom, budget / 3))",
     "            rawHeadroom = min(budget / 2, max(minHeadroom, budget / 2))"),
    ("idle LAN takes the whole window", P, "            rawHeadroom = (budget * 3) / 4", "            rawHeadroom = budget"),
    ("idle away takes the whole window", P, "            rawHeadroom = budget / 2", "            rawHeadroom = budget"),
    # The send gate.
    ("media priority sends anyway", P, "        if streaming && mediaPriorityBusy { return .deferForCredit }",
     "        if streaming && mediaPriorityBusy { return .sendNow }"),
    ("unconfirmed credit sends anyway", P, "        guard credit.confirmed else { return .deferForCredit }",
     "        guard credit.confirmed else { return .sendNow }"),
    # ViewerCredit's accounting.
    ("pending counts every byte ever sent", C, "    var pending: Int { Int(sent - acknowledged) }",
     "    var pending: Int { Int(sent) }"),
    ("the budget loses its 8 KiB floor", C, "        return min(1 << 20, max(8192, Int(bytes)))",
     "        return min(1 << 20, max(0, Int(bytes)))"),
    ("handing a byte counts two", C, "        sent += UInt64(bytes)", "        sent += UInt64(bytes) + 1"),
    # FileSendSession.
    ("the idle timeout is exclusive", F,
     "        case .sending: return now - lastActivityAt >= FileTransfer.transferIdleTimeout",
     "        case .sending: return now - lastActivityAt > FileTransfer.transferIdleTimeout"),
    ("a zero-progress ack moves the idle deadline", F,
     "        if ack.received > ackedOffset {\n            ackedOffset = ack.received\n            lastActivityAt = now\n        }",
     "        ackedOffset = ack.received\n        lastActivityAt = now"),
    ("sending a chunk moves the idle deadline", F, "        sentOffset = endOffset\n        return true",
     "        sentOffset = endOffset\n        lastActivityAt = now\n        return true"),
    ("the transport window never bounds the sender", F,
     "        let effectiveWindow = maxWindowBytes.map { min(windowBytes, max(1, $0)) } ?? windowBytes",
     "        let effectiveWindow = maxWindowBytes.map { max(windowBytes, max(1, $0)) } ?? windowBytes"),
    ("an unverified completion completes", F,
     "              complete.verified, sentOffset == offer.size else { return false }",
     "              !complete.verified, sentOffset == offer.size else { return false }"),
    # The messages' validity.
    ("any sha256 is valid", F,
     "        guard value.utf8.count == 64 else { return false }\n        return value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }",
     "        return true"),
    ("any token is valid", F, "        WindowPickerMessage.isLowercaseUUID(value)", "        return true"),
    # The sender's outcomes.
    ("a save failure loses its sentence", F,
     '            case "cantSave":\n                return "Couldn’t save in that folder. Choose one you can write to, such as Downloads."',
     '            case "cantSave":\n                return nil'),
    ("a cancel for another id reports the save failure", S, "               cancel.id == completed.id,",
     "               cancel.id != completed.id,"),
    ("a cancel from another connection reports the save failure", S,
     "        if let completed, completed.recipient.connection === connection,",
     "        if let completed, completed.recipient.connection !== connection,"),
    # Reading the file.
    ("a regular file is refused", IO,
     "        guard (st.st_mode & S_IFMT) == S_IFREG else { return .failure(.notRegularFile) }",
     "        guard (st.st_mode & S_IFMT) != S_IFREG else { return .failure(.notRegularFile) }"),
]
sys.exit(0 if module.mutate("file-transfer", M, sys.argv[1]) else 1)
