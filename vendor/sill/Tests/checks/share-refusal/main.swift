import Foundation
import Network

func require(_ ok: @autoclosure () -> Bool, _ why: String) {
    if !ok() { fatalError(why) }
}

@MainActor
func until(_ stage: String, _ condition: () -> Bool) async {
    let start = ProcessInfo.processInfo.systemUptime
    while !condition() {
        if ProcessInfo.processInfo.systemUptime - start > 6 {
            fatalError("Timed out waiting for " + stage)
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

func rawSend(_ data: Data, on conn: NWConnection) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        conn.send(content: data, completion: .contentProcessed { error in
            require(error == nil, "raw send failed")
            continuation.resume()
        })
    }
}

func rawReceive(_ length: Int, from conn: NWConnection) async -> Data {
    await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
        rawReceiveExact(length, buffer: Data(), from: conn, continuation: continuation)
    }
}

func rawReceiveExact(_ length: Int, buffer: Data, from conn: NWConnection,
                     continuation: CheckedContinuation<Data, Never>) {
    let needed = length - buffer.count
    guard needed > 0 else {
        continuation.resume(returning: buffer)
        return
    }
    conn.receive(minimumIncompleteLength: 1, maximumLength: needed) { chunk, _, isComplete, error in
        guard error == nil, let chunk, !chunk.isEmpty else {
            continuation.resume(returning: buffer)
            return
        }
        var next = buffer
        next.append(chunk)
        if next.count >= length || isComplete {
            continuation.resume(returning: next)
        } else {
            rawReceiveExact(length, buffer: next, from: conn, continuation: continuation)
        }
    }
}

func staged(_ work: URL, _ name: String, _ bytes: Data) throws -> SharedInboxClient.StagedFile {
    let url = work.appendingPathComponent(name)
    try bytes.write(to: url)
    return .init(url: url, name: name, size: UInt64(bytes.count), type: nil)
}

func shareFolders(in outbox: URL) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(at: outbox, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.lastPathComponent.hasPrefix("share-") }
}

func handoff(_ files: [SharedInboxClient.StagedFile], _ batchID: String,
             to endpoint: SharedInbox.EndpointInfo,
             queue: DispatchQueue) async -> SharedInboxClient.SendOutcome {
    await withCheckedContinuation { continuation in
        _ = SharedInboxClient.sendBatch(files, batchID: batchID, to: endpoint, queue: queue) {
            continuation.resume(returning: $0)
        }
    }
}

let fm = FileManager.default
let work = fm.temporaryDirectory.appendingPathComponent("share-refusal-\(UUID().uuidString)", isDirectory: true)
try! fm.createDirectory(at: work, withIntermediateDirectories: true)
let outbox = work.appendingPathComponent("outbox", isDirectory: true)

var endpoint: SharedInbox.EndpointInfo?
let inbox = SharedInboxServer(outboxRoot: outbox) { value in
    DispatchQueue.main.async { endpoint = value }
}
let object = NSObject()
var handoffs = [[SharedInboxServer.ReceivedFile]]()
var acceptNext = true
inbox.registerTarget(.init(
    object: object,
    isSceneVisible: { true },
    takesImmediately: { true },
    lastUsedUptime: { 1 },
    deliver: { files, immediate in
        require(immediate, "one visible recipient")
        handoffs.append(files)
        return acceptNext
    }))
inbox.ensureListening()
await until("handoff endpoint") { endpoint != nil }
print("PASS the inbox is listening with one visible target")

// Batch A goes over a raw socket, which keeps the receiver busy while it waits for A's file bytes.
let port = NWEndpoint.Port(rawValue: endpoint!.port)!
let rawQueue = DispatchQueue(label: "fixture.raw")
let raw = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
raw.stateUpdateHandler = { _ in }
raw.start(queue: rawQueue)
await until("raw connection") { raw.state == .ready }

let secret = SharedInbox.decodeHex(endpoint!.secretHex)!
let nonce = SharedInbox.randomBytes(SharedInbox.nonceLength)
var hello = nonce
hello.append(SharedInbox.hmac(secret: secret, role: "appshare-handoff-client-v2", nonce: nonce))
await rawSend(hello, on: raw)
let serverHello = await rawReceive(SharedInbox.serverHelloLength, from: raw)
require(serverHello.count == SharedInbox.serverHelloLength
        && serverHello.first == SharedInbox.livenessByte, "server hello")
let challenge = serverHello.dropFirst().prefix(SharedInbox.nonceLength)
let transcript = nonce + challenge
let proof = SharedInbox.hmac(secret: secret, role: "appshare-handoff-transfer-v2", nonce: transcript)
let batchA = UUID().uuidString
let header = SharedInbox.TransferHeader(batchID: batchA, items: [.init(name: "a.bin", size: 8, type: nil)])
let headerBytes = try! JSONEncoder().encode(header)
let headerFrame = withUnsafeBytes(of: UInt32(headerBytes.count).bigEndian) { Data($0) } + headerBytes
await rawSend(proof + headerFrame, on: raw)
let ready = await rawReceive(1, from: raw)
require(ready.first == SharedInbox.AckStatus.ready.rawValue, "the receiver did not open batch A")

let stagedA = shareFolders(in: outbox)
require(stagedA.count == 1, "batch A did not stage exactly one share-* folder")
print("PASS batch A is open, acked ready, with one share-* folder staged")

let sendQueue = DispatchQueue(label: "fixture.share")
let bFile = try! staged(work, "b.bin", Data([0x42]))
let refusedB = await handoff([bFile], UUID().uuidString, to: endpoint!, queue: sendQueue)
require(refusedB == .rejected(.busy), "batch B was not refused as busy: \(refusedB)")
require(handoffs.isEmpty, "a refused batch was delivered")
require(shareFolders(in: outbox) == stagedA, "the refusal touched batch A's staging")
print("PASS batch B was refused as busy and batch A kept its share-* folder")

let aBytes = Data(repeating: 0x41, count: 8)
await rawSend(aBytes, on: raw)
let aAck = await rawReceive(1, from: raw)
require(aAck.first == SharedInbox.AckStatus.received.rawValue, "batch A was not acked received")
await until("batch A delivery") { handoffs.count == 1 }
require(handoffs[0].count == 1 && handoffs[0][0].name == "a.bin", "batch A delivered the wrong files")
require((try? Data(contentsOf: handoffs[0][0].url)) == aBytes, "batch A delivered the wrong bytes")
print("PASS batch A finished, was acked received and was delivered exactly once")

let cBytes = Data(repeating: 0x43, count: 3)
let cFile = try! staged(work, "c.bin", cBytes)
let receivedC = await handoff([cFile], UUID().uuidString, to: endpoint!, queue: sendQueue)
require(receivedC == .received, "the target stopped accepting after batch A: \(receivedC)")
await until("batch C delivery") { handoffs.count == 2 }
print("PASS the target survived and batch C was received")

acceptNext = false
let dFile = try! staged(work, "d.bin", Data([0x44]))
let refusedD = await handoff([dFile], UUID().uuidString, to: endpoint!, queue: sendQueue)
require(refusedD == .rejected(.notAccepted), "batch D was not refused as not accepted: \(refusedD)")
await until("batch D delivery attempt") { handoffs.count == 3 }
print("PASS batch D was refused as not accepted after delivery was attempted")

raw.cancel()
withExtendedLifetime((object, inbox)) {}
