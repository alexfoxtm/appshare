import CryptoKit
import Darwin
import Foundation
import Network

var passed = 0
var failed = 0

func check(_ ok: Bool, _ what: String) {
    if ok {
        passed += 1
        print("ok   \(what)")
    } else {
        failed += 1
        print("FAIL \(what)")
    }
}

let validID = "11111111-2222-4333-8444-555555555555"
let validSHA = String(repeating: "a", count: 64)

func makeConfirmedCredit(away: Bool, rttMs: Int, now: TimeInterval = 100.0) -> ViewerCredit {
    var credit = ViewerCredit(now: now, away: away)
    credit.handed(14)
    _ = credit.acknowledge(14, now: now + Double(rttMs) / 1000.0)
    credit.observeRTT(milliseconds: rttMs, now: now + 0.5)
    return credit
}

func checkMainCreditBoundedSend() {
    // 1. Non-credit peer preserves full 256 KiB window and 64 KiB chunk size.
    let noCredit = FileTransferCreditPolicy.allowance(credit: nil, bitrate: 15_000_000, streaming: true)
    check(noCredit.headroomBytes == nil && noCredit.windowBytes == FileTransfer.maxWindowBytes
          && noCredit.chunkPayloadBytes == FileTransfer.chunkSize,
          "non-credit peer keeps full 256 KiB window and 64 KiB chunks")

    // 2. ~100 KiB media window (2.5 Mbps away, ~160 ms jitter floor -> budget == 100_000 B):
    //    never pipelines 256 KiB; keeps streaming file traffic <= budget / 3 and idle <= budget / 2.
    var credit = makeConfirmedCredit(away: true, rttMs: 100)
    let bitrate = 2_500_000
    let budget = credit.budget(bitrate: bitrate)
    check((90_000...115_000).contains(budget), "fixture models a ~100 KiB media credit window (got \(budget) B)")

    let streamingAllow = FileTransferCreditPolicy.allowance(credit: credit, bitrate: bitrate, streaming: true)
    let idleAwayAllow = FileTransferCreditPolicy.allowance(credit: credit, bitrate: bitrate, streaming: false)
    check((streamingAllow.headroomBytes ?? Int.max) <= budget / 3 + 1,
          "streaming headroom stays within 1/3 of ~100 KiB window")
    check(streamingAllow.windowBytes < FileTransfer.maxWindowBytes
          && streamingAllow.windowBytes <= UInt64(streamingAllow.headroomBytes ?? 0),
          "streaming sender window never pipelines 256 KiB over ~100 KiB window")
    check((idleAwayAllow.headroomBytes ?? Int.max) <= budget / 2,
          "idle away headroom stays within 1/2 of ~100 KiB window")

    // 3. LAN peer (~128 KiB window at 15 Mbps, 10 ms RTT): idle LAN <= 3/4 budget, streaming <= 1/3 budget.
    let lanCredit = makeConfirmedCredit(away: false, rttMs: 10)
    let lanBudget = lanCredit.budget(bitrate: 15_000_000)
    let lanIdle = FileTransferCreditPolicy.allowance(credit: lanCredit, bitrate: 15_000_000, streaming: false)
    let lanStreaming = FileTransferCreditPolicy.allowance(credit: lanCredit, bitrate: 15_000_000, streaming: true)
    check((lanIdle.headroomBytes ?? Int.max) <= (lanBudget * 3) / 4
          && lanIdle.windowBytes < FileTransfer.maxWindowBytes,
          "idle LAN ~128 KiB window stays below 3/4 budget and never sends 256 KiB")
    check((lanStreaming.headroomBytes ?? Int.max) <= lanBudget / 3 + 1,
          "streaming LAN window reserves 2/3 for video/audio")

    // 4. Media priority: waiting video frames / keyframe recovery defer file chunks even when pending == 0.
    let probeWire = streamingAllow.chunkPayloadBytes + FileTransferCreditPolicy.chunkWireOverhead
    check(FileTransferCreditPolicy.gate(wireBytes: probeWire, credit: credit, bitrate: bitrate,
                                        streaming: true, mediaPriorityBusy: true) == .deferForCredit,
          "active media priority defers file transfer chunks")
    check(FileTransferCreditPolicy.gate(wireBytes: probeWire, credit: credit, bitrate: bitrate,
                                        streaming: true, mediaPriorityBusy: false) == .sendNow,
          "chunk sends once media priority clears and headroom fits")

    // 5. End-to-end disposable 300 KiB transfer over ~100 KiB streaming credit window:
    //    exact ViewerCredit byte accounting, never exceeds headroom, completes cleanly.
    let fileSize: UInt64 = 300 * 1024
    let offer = FileTransfer.Offer(id: validID, name: "fixture.bin", size: fileSize, sha256: validSHA)
    guard var session = FileSendSession(offer: offer, now: 100.0) else {
        check(false, "valid offer constructs FileSendSession")
        return
    }
    check(session.onAccept(FileTransfer.Accept(id: validID, window: FileTransfer.maxWindowBytes), now: 101.0),
          "accept enters sending phase")

    let initialSent = credit.sent
    var totalWireSent: UInt64 = 0
    var maxObservedPending = 0
    var chunksSent = 0
    var t: TimeInterval = 101.0

    while let range = session.nextChunkRange(maxWindowBytes: streamingAllow.windowBytes,
                                             maxChunkBytes: streamingAllow.chunkPayloadBytes) {
        let chunkLen = Int(range.count)
        let wireBytes = chunkLen + FileTransferCreditPolicy.chunkWireOverhead
        let gate = FileTransferCreditPolicy.gate(wireBytes: wireBytes, credit: credit, bitrate: bitrate,
                                                 streaming: true, mediaPriorityBusy: false)
        check(gate == .sendNow, "chunk \(chunksSent) fits streaming headroom (\(wireBytes) B)")
        check(session.noteChunkSent(endOffset: range.upperBound, now: t), "noteChunkSent advances sentOffset")
        credit.handed(wireBytes)
        totalWireSent += UInt64(wireBytes)
        maxObservedPending = max(maxObservedPending, credit.pending)
        chunksSent += 1

        // No second chunk fits while the first occupies streaming headroom.
        check(session.nextChunkRange(maxWindowBytes: streamingAllow.windowBytes,
                                     maxChunkBytes: streamingAllow.chunkPayloadBytes) == nil,
              "window holds at bounded headroom until receiver ack")

        // Peer acknowledges credit bytes and file transfer offset.
        t += 0.05
        check(credit.acknowledge(credit.sent, now: t), "ViewerCredit acknowledges exact handed wire bytes")
        check(session.onAck(FileTransfer.Ack(id: validID, received: range.upperBound), now: t),
              "FileSendSession advances on monotonic ack")
    }

    check(chunksSent >= 9, "300 KiB over ~33 KiB streaming chunks splits into bounded chunks (sent \(chunksSent))")
    check(maxObservedPending <= (streamingAllow.headroomBytes ?? 0),
          "peak pending bytes (\(maxObservedPending)) never exceeded headroom (\(streamingAllow.headroomBytes ?? 0))")
    check(credit.sent - initialSent == totalWireSent,
          "ViewerCredit.sent byte accounting matches exact handed wire bytes")
    check(session.onComplete(FileTransfer.Complete(id: validID, verified: true), now: t + 0.05),
          "session completes after verified transfer")
    check(session.phase == .completed, "session reaches completed phase")
}

func checkScopedRecipientMediaPriority() {
    let credit = makeConfirmedCredit(away: true, rttMs: 100)
    let bitrate = 2_500_000
    let waiting = FileTransferCreditPolicy.isStreaming(streaming: true, scoped: true, isRecipient: false)
    let active = FileTransferCreditPolicy.isStreaming(streaming: true, scoped: true, isRecipient: true)
    let idleAllowance = FileTransferCreditPolicy.allowance(credit: credit, bitrate: bitrate, streaming: waiting)
    let busyAllowance = FileTransferCreditPolicy.allowance(credit: credit, bitrate: bitrate, streaming: active)
    let wireBytes = idleAllowance.chunkPayloadBytes + FileTransferCreditPolicy.chunkWireOverhead
    check(!waiting && active && idleAllowance.windowBytes > busyAllowance.windowBytes
          && FileTransferCreditPolicy.gate(wireBytes: wireBytes, credit: credit, bitrate: bitrate,
                                           streaming: waiting, mediaPriorityBusy: true) == .sendNow,
          "a waiting device can receive a file while another device owns the scoped video")
    check(FileTransferCreditPolicy.gate(wireBytes: wireBytes, credit: credit, bitrate: bitrate,
                                        streaming: active, mediaPriorityBusy: true) == .deferForCredit
          && FileTransferCreditPolicy.isStreaming(streaming: true, scoped: false, isRecipient: false)
          && !FileTransferCreditPolicy.isStreaming(streaming: false, scoped: true, isRecipient: true),
          "active and legacy streams retain media priority and a stopped stream has none")
}

func checkFailureCreditPressureAndNoMovingDeadlines() {
    // 1. Unconfirmed credit defers chunks instead of treating credit wait as disconnect.
    let unconfirmed = ViewerCredit(now: 200.0, away: true)
    check(FileTransferCreditPolicy.gate(wireBytes: 8_192, credit: unconfirmed, bitrate: 2_500_000,
                                        streaming: false, mediaPriorityBusy: false) == .deferForCredit,
          "unconfirmed ViewerCredit defers file chunks")

    // 2. Temporary credit pressure (media bytes in flight) defers without failing; frees on ack.
    var busyCredit = makeConfirmedCredit(away: true, rttMs: 100, now: 200.0)
    let bitrate = 2_500_000
    let allow = FileTransferCreditPolicy.allowance(credit: busyCredit, bitrate: bitrate, streaming: true)
    let chunkWire = allow.chunkPayloadBytes + FileTransferCreditPolicy.chunkWireOverhead
    busyCredit.handed(60_000, frameAt: 201.0) // live video occupies 60 KiB of the ~100 KiB window
    check(FileTransferCreditPolicy.gate(wireBytes: chunkWire, credit: busyCredit, bitrate: bitrate,
                                        streaming: true, mediaPriorityBusy: false) == .deferForCredit,
          "media backlog temporarily defers file chunk without disconnect")
    busyCredit.handed(8_000, frameAt: 201.1)
    busyCredit.handed(StreamMessage.headerLength) // keep-alive tick sent after the next frame
    check(busyCredit.acknowledge(busyCredit.sent - 8_014, now: 201.2), "ack clears the older video backlog")
    check(FileTransferCreditPolicy.gate(wireBytes: chunkWire, credit: busyCredit, bitrate: bitrate,
                                        streaming: true, mediaPriorityBusy: false) == .sendNow,
          "deferred chunk resumes with a frame and tick still outstanding")

    // 3. Minimum 8 KiB ViewerCredit floor still fits a bounded chunk inside half the window.
    var floorCredit = makeConfirmedCredit(away: true, rttMs: 10, now: 200.0)
    floorCredit.measuredBitrate = 650_000
    let floorBudget = floorCredit.budget(bitrate: 650_000)
    let floorAllow = FileTransferCreditPolicy.allowance(credit: floorCredit, bitrate: 650_000, streaming: true)
    let floorWire = floorAllow.chunkPayloadBytes + FileTransferCreditPolicy.chunkWireOverhead
    check(floorWire <= (floorAllow.headroomBytes ?? 0) && (floorAllow.headroomBytes ?? Int.max) <= floorBudget / 2,
          "thin credit floor keeps single chunk wire size (\(floorWire) B) within half of \(floorBudget) B budget")
    floorCredit.handed(StreamMessage.headerLength)
    check(FileTransferCreditPolicy.gate(wireBytes: floorWire, credit: floorCredit, bitrate: 650_000,
                                        streaming: true, mediaPriorityBusy: false) == .sendNow,
          "a tick in flight doesn't starve file chunks at the credit floor")

    // 4. No moving deadlines: local chunk queueing and zero-progress duplicate acks do not extend timeout.
    let offer = FileTransfer.Offer(id: validID, name: "stalled.bin", size: 128 * 1024, sha256: validSHA)
    guard var session = FileSendSession(offer: offer, now: 300.0) else {
        check(false, "stalled offer constructs FileSendSession")
        return
    }
    check(session.onAccept(FileTransfer.Accept(id: validID, window: FileTransfer.maxWindowBytes), now: 305.0),
          "accept sets sending baseline at t=305")
    let baseline = session.lastActivityAt
    check(session.noteChunkSent(endOffset: 16_384, now: 320.0), "noteChunkSent succeeds at t=320")
    check(session.lastActivityAt == baseline, "noteChunkSent does not move idle deadline forward")
    check(session.onAck(FileTransfer.Ack(id: validID, received: 0), now: 325.0), "duplicate zero-progress ack accepted")
    check(session.lastActivityAt == baseline, "zero-progress ack does not move idle deadline forward")
    check(!session.isTimedOut(now: 334.9), "not timed out before 30 s idle limit")
    check(session.isTimedOut(now: 335.0), "stalled transfer hits exact 30 s idle timeout without moving deadline")

    // 5. Distinct structured send results prevent reporting policy/lock/revoke refusals as disconnect.
    let distinctResults: Set<String> = [
        "\(FileTransferSendResult.sent)",
        "\(FileTransferSendResult.disconnected)",
        "\(FileTransferSendResult.revoked)",
        "\(FileTransferSendResult.locked)",
        "\(FileTransferSendResult.backgroundPaused)",
        "\(FileTransferSendResult.cancelled)",
        "\(FileTransferSendResult.policyRefused)",
    ]
    check(distinctResults.count == 7, "all 7 structured FileTransferSendResult outcomes are distinct")
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func receiptOffer(name: String, data: Data, sha: String? = nil) -> FileTransfer.Offer {
    FileTransfer.Offer(id: validID, name: name, size: UInt64(data.count), sha256: sha ?? sha256Hex(data))
}

func makeReceiptRoot() -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("apple-file-receipt-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

func sameFile(_ a: URL, _ b: URL) -> Bool {
    a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
}

func isMode(_ url: URL, _ kind: mode_t, _ perms: mode_t) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == kind && (st.st_mode & 0o777) == perms
}

func expectFault(_ fault: AppleFileReceipt.Fault, _ what: String, _ body: () throws -> Void) {
    do {
        try body()
        check(false, what)
    } catch let error as AppleFileReceipt.Fault {
        check(error == fault, error == fault ? what : "\(what) threw \(error)")
    } catch {
        check(false, "\(what) threw \(error)")
    }
}

func checkReceiptStoresExactFile() {
    let fm = FileManager.default
    let root = makeReceiptRoot()
    defer { try? fm.removeItem(at: root) }
    let marker = root.appendingPathComponent("keep-me")
    fm.createFile(atPath: marker.path, contents: Data("stay".utf8))

    let head = Data((0..<FileTransfer.chunkSize).map { UInt8($0 % 251) })
    let tail = Data("end-of-file".utf8)
    let payload = head + tail
    let offer = receiptOffer(name: "Photo (1).bin", data: payload)
    guard let receipt = try? AppleFileReceipt(offer: offer, root: root) else {
        check(false, "multi-chunk offer creates a receipt")
        return
    }
    let directory = receipt.url.deletingLastPathComponent()
    check(receipt.received == 0 && isMode(receipt.url, S_IFREG, 0o600),
          "init creates an empty private file and no earlier write")
    check(isMode(directory, S_IFDIR, 0o700) && UUID(uuidString: directory.lastPathComponent) != nil
          && sameFile(directory.deletingLastPathComponent(), root),
          "file sits in a private UUID directory directly under the root")
    check(receipt.url.lastPathComponent == "Photo (1).bin", "stored name is the sanitized original")

    do {
        try receipt.append(FileTransfer.Chunk(id: validID, offset: 0, data: head))
        check(receipt.received == UInt64(head.count), "first chunk advances to its exact end")
        try receipt.append(FileTransfer.Chunk(id: validID, offset: UInt64(head.count), data: tail))
        check(receipt.received == UInt64(payload.count), "second chunk completes the declared size")
        try receipt.verify()
    } catch {
        check(false, "multi-chunk receipt verifies (\(error))")
        return
    }
    check((try? Data(contentsOf: receipt.url)) == payload, "verified file matches every chunk byte")
    let names = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
        .map(\.lastPathComponent)
    check(names == ["Photo (1).bin"], "the receipt directory contains only the original file")

    let verifiedURL = receipt.url
    receipt.discard()
    check(!fm.fileExists(atPath: verifiedURL.path) && !fm.fileExists(atPath: directory.path),
          "discard removes the verified receipt directory")
    check((try? Data(contentsOf: marker)) == Data("stay".utf8), "discard leaves the root's other files")

    let empty = receiptOffer(name: "empty.txt", data: Data(), sha: FileTransfer.emptySHA256)
    var emptyURL: URL?
    do {
        let zero = try AppleFileReceipt(offer: empty, root: root)
        emptyURL = zero.url
        check(zero.received == 0, "zero-byte receipt starts empty")
        try zero.verify()
        check((try? Data(contentsOf: zero.url)) == Data(), "zero-byte verify leaves an empty file")
        check(isMode(zero.url, S_IFREG, 0o600), "zero-byte file is a private regular file")
    } catch {
        check(false, "zero-byte receipt verifies (\(error))")
    }
    if let emptyURL {
        check(!fm.fileExists(atPath: emptyURL.path), "deinit removes a verified zero-byte receipt")
    }

    let real = root.appendingPathComponent("real-dir", isDirectory: true)
    let link = root.appendingPathComponent("root-link")
    let keeper = real.appendingPathComponent("keeper")
    do {
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        fm.createFile(atPath: keeper.path, contents: Data("keep".utf8))
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let linked = try AppleFileReceipt(offer: receiptOffer(name: "inside.bin", data: Data("via".utf8)), root: link)
        let linkedURL = linked.url
        try linked.append(FileTransfer.Chunk(id: validID, offset: 0, data: Data("via".utf8)))
        try linked.verify()
        check(sameFile(linkedURL.deletingLastPathComponent().deletingLastPathComponent(), real),
              "a symlinked root still stores the file in one new directory")
        linked.discard()
        check(!fm.fileExists(atPath: linkedURL.path), "discard removes the directory reached through the root link")
        check((try? Data(contentsOf: keeper)) == Data("keep".utf8) && fm.fileExists(atPath: link.path),
              "cleanup leaves the symlink root and the target's other files")
    } catch {
        check(false, "symlinked root receipt (\(error))")
    }
}

func checkReceiptRejectsBadOffsetAndHash() {
    let fm = FileManager.default
    let root = makeReceiptRoot()
    defer { try? fm.removeItem(at: root) }
    let marker = root.appendingPathComponent("keep-me")
    fm.createFile(atPath: marker.path, contents: Data("stay".utf8))
    let before = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))?.map(\.lastPathComponent).sorted()

    let body = Data("abcdefghij".utf8)
    guard let receipt = try? AppleFileReceipt(offer: receiptOffer(name: "notes.txt", data: body), root: root) else {
        check(false, "offset fixture creates a receipt")
        return
    }
    let partialDir = receipt.url.deletingLastPathComponent()
    do {
        try receipt.append(FileTransfer.Chunk(id: validID, offset: 0, data: Data("abcde".utf8)))
    } catch {
        check(false, "first chunk of the offset fixture (\(error))")
        return
    }
    expectFault(.invalid, "a gap offset is invalid") {
        try receipt.append(FileTransfer.Chunk(id: validID, offset: 8, data: Data("ij".utf8)))
    }
    check(!fm.fileExists(atPath: partialDir.path), "bad offset deletes the receipt directory immediately")
    expectFault(.invalid, "a cleaned-up receipt refuses another chunk") {
        try receipt.append(FileTransfer.Chunk(id: validID, offset: 5, data: Data("fghij".utf8)))
    }

    let whole = Data("hash-me".utf8)
    guard let mismatched = try? AppleFileReceipt(offer: receiptOffer(name: "hash.txt", data: whole, sha: validSHA), root: root) else {
        check(false, "hash fixture creates a receipt")
        return
    }
    let hashDir = mismatched.url.deletingLastPathComponent()
    expectFault(.hashMismatch, "a completed file with the wrong sha256 is a hash mismatch") {
        try mismatched.append(FileTransfer.Chunk(id: validID, offset: 0, data: whole))
        try mismatched.verify()
    }
    check(!fm.fileExists(atPath: hashDir.path), "hash mismatch deletes the receipt directory")

    let otherID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    guard let wrong = try? AppleFileReceipt(offer: receiptOffer(name: "id.txt", data: Data("xyz".utf8)), root: root) else {
        check(false, "id fixture creates a receipt")
        return
    }
    let idDir = wrong.url.deletingLastPathComponent()
    expectFault(.invalid, "a chunk for another transfer id is invalid") {
        try wrong.append(FileTransfer.Chunk(id: otherID, offset: 0, data: Data("xyz".utf8)))
    }
    check(!fm.fileExists(atPath: idDir.path), "wrong transfer id deletes the receipt directory")

    guard let short = try? AppleFileReceipt(offer: receiptOffer(name: "short.txt", data: Data("12345".utf8)), root: root) else {
        check(false, "short fixture creates a receipt")
        return
    }
    let shortDir = short.url.deletingLastPathComponent()
    expectFault(.invalid, "verify before the declared size is invalid") {
        try short.append(FileTransfer.Chunk(id: validID, offset: 0, data: Data("123".utf8)))
        try short.verify()
    }
    check(!fm.fileExists(atPath: shortDir.path), "a short verify deletes the receipt directory")

    let blocked = root.appendingPathComponent("not-a-directory")
    fm.createFile(atPath: blocked.path, contents: Data("root".utf8))
    expectFault(.storage, "a file root reports a storage failure") {
        _ = try AppleFileReceipt(offer: receiptOffer(name: "child.txt", data: Data("no".utf8)), root: blocked)
    }
    check((try? Data(contentsOf: blocked)) == Data("root".utf8), "a refused root is left untouched")

    for name in ["../outside.txt", "..", "nested/name.txt", "notes.txt ", "spaced .txt/"] {
        expectFault(.invalid, "refuses \(name.debugDescription)") {
            _ = try AppleFileReceipt(offer: receiptOffer(name: name, data: Data("x".utf8)), root: root)
        }
    }
    let after = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))?.map(\.lastPathComponent).sorted()
    let expected = (before ?? []) + ["not-a-directory"]
    check(after == expected.sorted(), "refused names and a bad root create no receipt directory")
    check((try? Data(contentsOf: marker)) == Data("stay".utf8), "failed receipts leave the root's other files")
}

func checkGalaxyUpdateControls() {
    let digest = String(repeating: "a", count: 64)
    let artifact = FileTransfer.UpdateArtifact(packageName: "dev.appshare.android.debug",
                                               versionName: "0.6.2", build: 145, size: 4096, sha256: digest)
    let checkMessage = FileTransfer.Message.updateCheck(.init(id: validID))
    let infoMessage = FileTransfer.Message.updateInfo(.init(id: validID, artifact: artifact))
    let getMessage = FileTransfer.Message.updateDownload(.init(id: validID, sha256: digest))
    for (op, message) in [(7, checkMessage), (8, infoMessage), (9, getMessage)] {
        let bytes = message.encoded()
        check(bytes?.first == UInt8(op) && bytes.flatMap(FileTransfer.Message.parse) == message,
              "update op \(op) round-trips on the existing file channel")
    }

    let badRequest = FileTransfer.Message.updateDownload(.init(id: validID, sha256: "../update"))
    let badResponse = FileTransfer.Message.updateInfo(.init(id: validID, artifact: artifact, error: "ambiguous"))
    check(badRequest.encoded() == nil && badResponse.encoded() == nil
          && FileTransfer.Message.parse(Data([7]) + Data(repeating: 0, count: 2048)) == nil,
          "refuse unsafe or oversized update controls")
}

func checkAppleUpdateControls() {
    let offer = FileTransfer.AppleUpdateOffer(ticket: validID, version: "0.6.2", build: 60)
    for (op, message) in [(10, FileTransfer.Message.appleUpdateCheck(.init(id: validID, build: 59))),
                          (11, .appleUpdateInfo(.init(id: validID, offer: offer))),
                          (12, .appleUpdateInstall(.init(id: validID, ticket: offer.ticket)))] {
        let bytes = message.encoded()
        check(bytes?.first == UInt8(op) && bytes.flatMap(FileTransfer.Message.parse) == message,
              "Apple update op \(op) round-trips on the file channel")
    }
    let invalid = FileTransfer.Message.appleUpdateInstall(.init(id: validID, ticket: "device path"))
    check(invalid.encoded() == nil, "Apple update install requires an opaque offer token")
}

@MainActor
func checkLateSaveFailure() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("empty.txt")
    try Data().write(to: file)

    let connection = NWConnection(host: "localhost", port: 1, using: .tcp)
    let foreign = NWConnection(host: "localhost", port: 1, using: .tcp)
    let cases = [
        ("cantSave", "Couldn’t save in that folder. Choose one you can write to, such as Downloads."),
        ("noRoom", "That folder doesn’t have enough free space. Free some space, or choose another."),
    ]
    for (reason, sentence) in cases {
        let server = StreamServer()
        let sender = HostFileTransfer(server: server)
        sender.start(fileURL: file, to: ScopedRecipientChoice(connection: connection), recipientName: "Galaxy") {
            $0.connection === connection
        }
        let deadline = Date().addingTimeInterval(3)
        while server.offer == nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard let offer = server.offer else {
            check(false, "fixture prepared the empty file for \(reason)")
            continue
        }
        func receive(_ message: FileTransfer.Message, from source: NWConnection = connection) {
            sender.receive(.init(kind: .fileTransfer, timestamp: 0, isKeyframe: false, payload: message.encoded()!), from: source)
        }
        receive(.accept(.init(id: offer.id)))
        receive(.complete(.init(id: offer.id, verified: true)))
        let cancel = FileTransfer.Message.cancel(.init(id: offer.id, reason: reason))
        receive(cancel, from: foreign)
        receive(.cancel(.init(id: UUID().uuidString.lowercased(), reason: reason)))
        check(sender.status.phase == .completed(fileName: offer.name, recipientName: "Galaxy"),
              "only the exact completed transfer and recipient can report \(reason)")
        if reason == "noRoom" { sender.dismissStatus() }
        receive(cancel)
        check(sender.status.phase == .failed(fileName: offer.name, message: sentence),
              "verified completion preserves a subsequent \(reason) failure")
    }
}

checkGalaxyUpdateControls()
checkAppleUpdateControls()
checkMainCreditBoundedSend()
checkScopedRecipientMediaPriority()
checkFailureCreditPressureAndNoMovingDeadlines()
checkReceiptStoresExactFile()
checkReceiptRejectsBadOffsetAndHash()
try MainActor.assumeIsolated { try checkLateSaveFailure() }
print("file-transfer: \(passed) of \(passed + failed) checks passed")
exit(failed == 0 ? 0 : 1)
