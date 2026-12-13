import Foundation

// Only approved metadata crosses this local adapter. No document, connection or byte stream.
let fields = readLine()!.split(separator: " ").map {String($0)}
precondition(fields.count == 4)
let owner = UUID()
let maxUpload = AppShareFileSelectionPolicy.maximumSendBytes
let maxReceive = AppShareFileSelectionPolicy.maximumReceivedBytes
precondition(maxUpload == UploadWire.maxFileSize && maxUpload == UInt64(fields[1]))
precondition(maxReceive == FileTransfer.maxFileSize && maxReceive == UInt64(fields[3]))
let file = AppShareFileCandidate(isFileURL: true, isDirectory: false, isRegularFile: true,
  name: fields[0], byteCount: maxUpload)
let accepted = AppShareFileSelectionPolicy.decideSendSource(owner: owner, currentOwner: owner, candidates: [file])
guard case .accept(let info) = accepted else {fatalError("Unexpected file refusal")}
precondition(AppShareFileSelectionPolicy.decideExport(owner: owner,currentOwner: owner,
  name: fields[2],byteCount: maxReceive) == .accept(.init(name: fields[2],byteCount: maxReceive)))
var hello = Hello(appVersion: "0.7.0", build: "test", protocol: 1, device: "Synthetic")
hello.fileChannel = 1
hello.fileSend = 1
hello.uploadGrantBinding = 1
precondition(FileChannel.request(from: hello) == .init(direction: .send, bindsUploadGrant: true))
let grant = UUID()
let launch = UUID().uuidString.lowercased()
let listing = FileChannel.list(macName: "Example", launchID: launch, direction: .send, uploadGrant: grant)
precondition(FileChannel.isNarrowList(listing, direction: .send, uploadGrant: grant))
let sample = FileTransfer.Offer(id: UUID().uuidString.lowercased(),name: UploadNames.clean(info.name),
  size: info.byteCount,sha256: String(repeating:"a",count:64),uploadGrant:grant)
let encoded = UploadWire.Frame.offer(sample).encoded()!
guard case .offer(let packet)? = UploadWire.Frame.parse(encoded, fromDevice:true) else {fatalError("Expected typed offer")}
precondition(sample == packet && packet.name == file.name)
precondition(FileChannel.transferID(encoded,direction:.send) == sample.id)
precondition(FileChannel.offerGrant(encoded) == grant)
precondition(!FileChannel.admitsDeviceControl(encoded,direction:.receive))
let tooLarge = AppShareFileCandidate(isFileURL:true,isDirectory:false,isRegularFile:true,
  name:file.name,byteCount:maxUpload+1)
precondition(AppShareFileSelectionPolicy.decideSendSource(owner:owner,currentOwner:owner,candidates:[tooLarge]) == .refuse(.tooLarge))
precondition(AppShareFileSelectionPolicy.decideSendSource(owner:owner,currentOwner:nil,candidates:[file]) == .refuse(.notCurrent))
precondition(AppShareFileSelectionPolicy.decideExport(owner:owner,currentOwner:owner,name:fields[2],byteCount:maxReceive+1) == .refuse(.tooLarge))
precondition(!FileChannel.isNarrowList(listing, direction:.send, uploadGrant:UUID()))
hello.terminalConsent = 1
precondition(FileChannel.request(from: hello) == nil)
print("PASS Apple, Galaxy and host identify the same 2 GiB send and 100 MiB receive limits. Synthetic offer, upload grant and negative cases matched.")
