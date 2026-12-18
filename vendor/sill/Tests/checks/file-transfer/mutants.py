"""Mutants of file transfer's credit policy, wire rules, sender session, Mac sender and Apple
receipt (FileTransferCreditPolicy.swift, ViewerCredit in FramePacing.swift, FileTransfer.swift,
FileTransferSender.swift, FileTransferIO.swift and AppleFileReceipt.swift): each changes one
behavior and must make the check fail.
usage: mutants.py WORKTREE"""
import os, sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

CHECK = "file-transfer"
CP = "Sources/SillHost/FileTransferCreditPolicy.swift"
FP = "Sources/SillHost/FramePacing.swift"
FT = "Sources/StreamProtocol/FileTransfer.swift"
FS = "Sources/SillHost/FileTransferSender.swift"
IO = "Sources/StreamProtocol/FileTransferIO.swift"
AR = "iOSClient/AppleFileReceipt.swift"

MUTANTS = [
    # The credit policy.
    ("a waiting device treated as streaming", CP,
     "streaming && (!scoped || isRecipient)", "streaming"),
    ("streaming keeps half the window", CP,
     "rawHeadroom = min(budget / 2, max(minHeadroom, budget / 3))",
     "rawHeadroom = min(budget / 2, max(minHeadroom, budget / 2))"),
    ("idle away keeps the whole window", CP,
     "rawHeadroom = budget / 2", "rawHeadroom = budget"),
    ("unconfirmed credit sends", CP,
     "guard credit.confirmed else { return .deferForCredit }",
     "guard credit.confirmed else { return .sendNow }"),
    ("media priority ignored when not streaming", CP,
     "if streaming && mediaPriorityBusy { return .deferForCredit }",
     "if mediaPriorityBusy { return .deferForCredit }"),
    ("the admission limit ignores media", CP,
     "let limit = fileHeadroom + (budget - fileHeadroom) / 2",
     "let limit = fileHeadroom + (budget - fileHeadroom)"),
    # The credit itself.
    ("pending counts every byte sent", FP,
     "var pending: Int { Int(sent - acknowledged) }", "var pending: Int { Int(sent) }"),
    ("away jitter floor capped at 0.6 s", FP,
     "let jitterFloor = away ? min(0.16, minimumRTT * 1.75 + 0.025) : 0.035",
     "let jitterFloor = away ? min(0.6, minimumRTT * 1.75 + 0.025) : 0.035"),
    # The wire and sender session.
    ("the idle timeout is 31 s", FT,
     "public static let transferIdleTimeout: TimeInterval = 30",
     "public static let transferIdleTimeout: TimeInterval = 31"),
    ("a duplicate ack refused", FT,
     "ack.received >= ackedOffset, ack.received <= sentOffset",
     "ack.received > ackedOffset, ack.received <= sentOffset"),
    ("a sent chunk moves the idle deadline", FT,
     "        _ = now\n        guard phase == .sending, endOffset > sentOffset",
     "        lastActivityAt = now\n        guard phase == .sending, endOffset > sentOffset"),
    ("an update download without a digest", FT,
     "public var isValid: Bool { FileTransfer.isValidToken(id) && FileTransfer.isValidSHA256(sha256) }",
     "public var isValid: Bool { FileTransfer.isValidToken(id) }"),
    ("an Apple install without a token", FT,
     "public var isValid: Bool { FileTransfer.isValidToken(id) && FileTransfer.isValidToken(ticket) }",
     "public var isValid: Bool { FileTransfer.isValidToken(id) }"),
    # The Mac sender.
    ("a save failure taken from another connection", FS,
     "if let completed, completed.recipient.connection === connection,",
     "if let completed,"),
    ("an accept for another transfer taken", FS,
     "guard accept.id == transfer.session.id else { return }",
     "guard accept.id != transfer.session.id else { return }"),
    ("a completed transfer forgotten", FS,
     "completed = (complete.id, fileName, transfer.recipient)", "completed = nil"),
    ("a complete for another transfer taken", FS,
     "guard complete.id == transfer.session.id else { return }",
     "guard complete.id != transfer.session.id else { return }"),
    # Reading the file.
    ("a read at the end counts as data", IO,
     "while offset < size {", "while offset <= size {"),
    # The receipt.
    ("the receipt directory is public", AR,
     "fchmod(fd, 0o700) == 0", "fchmod(fd, 0o755) == 0"),
    ("the receipt file is group-readable", AR,
     "fchmod(fd, 0o600) != 0", "fchmod(fd, 0o644) != 0"),
    ("a gap chunk accepted", AR,
     "guard chunk.isValid, chunk.id == offer.id, chunk.offset == received else { throw invalidate(.invalid) }",
     "guard chunk.isValid, chunk.id == offer.id else { throw invalidate(.invalid) }"),
    ("a hash mismatch read as invalid", AR,
     "guard digest == offer.sha256 else { throw invalidate(.hashMismatch) }",
     "guard digest == offer.sha256 else { throw invalidate(.invalid) }"),
    ("a short file verified", AR,
     "guard received == offer.size, fileStillOurs() else { throw invalidate(.invalid) }",
     "guard fileStillOurs() else { throw invalidate(.invalid) }"),
    ("a sanitized name accepted", AR,
     "name == offer.name,\n              isSingleComponent(name)",
     "isSingleComponent(name)"),
    ("deinit leaves the file", AR,
     "    deinit {\n        removeOwnDirectory()\n    }", "    deinit {\n    }"),
]

root = sys.argv[1]
sys.exit(0 if module.mutate(CHECK, MUTANTS, root) else 1)
