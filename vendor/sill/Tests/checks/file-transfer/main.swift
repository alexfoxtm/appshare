import Foundation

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

checkMainCreditBoundedSend()
checkFailureCreditPressureAndNoMovingDeadlines()
print("file-transfer: \(passed) of \(passed + failed) checks passed")
exit(failed == 0 ? 0 : 1)
