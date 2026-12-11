import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// Round 2. Ports the native hardware live-path design from AppShare's
// Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/HEVCDisplayView.swift (apply/enqueue/checkLayer:
//     format dedupe, sample preparation, flush + wait-for-keyframe)
//   vendor/sill/iOSClient/KeyframePicture.swift (formatDescription/
//     sampleBuffer/decode: one frame through a VTDecompressionSession)
//   vendor/sill/Sources/StreamProtocol/StreamMessage.swift (StreamMessageKind,
//     StreamHeader, ParameterSets)
//   vendor/sill/iOSClient/StreamFit.swift (SampleGate: (grant, format)
//     generations, bounded pending, overflow drops + keyframe recovery)
// Display/zoom/cursor/PiP layers stay out of scope for this slice.
//
// Round 1 (f1bdddc4) decoded synchronously on the caller and timed the wait
// after submission; the installed SDK's VTDecompressionSession.h states that
// with both decode flags clear the callback runs before return, so that bound
// was false and a slow submit held the queue. Round 2 removes the synchronous
// path entirely: submission only admits, the decoder always decodes
// asynchronously (kVTDecodeFrame_EnableAsynchronousDecompression), the
// deadline runs from admission, and results publish later through a
// generation gate. No UIKit/Expo import, so the simulator-SDK typecheck and
// the macOS harness cover this file.

/// HEVC parameter sets as the host sends them in kind 0
/// (`ParameterSets.encoded()`: nalLen(1) count(1), then per set length(2)
/// + bytes). Pinned to kind 0: nothing else on the wire parses as this.
struct MirrorHEVCParameterSets {
  var nalUnitHeaderLength: Int
  var sets: [Data]

  init(nalUnitHeaderLength: Int, sets: [Data]) {
    self.nalUnitHeaderLength = nalUnitHeaderLength
    self.sets = sets
  }

  func encoded() -> Data {
    var d = Data()
    d.append(UInt8(nalUnitHeaderLength))
    d.append(UInt8(sets.count))
    for s in sets {
      var len = UInt16(s.count).bigEndian
      withUnsafeBytes(of: &len) { d.append(contentsOf: $0) }
      d.append(s)
    }
    return d
  }

  init?(encoded d: Data) {
    guard d.count >= 2 else { return nil }
    let nalLen = Int(d[d.startIndex])
    let count = Int(d[d.startIndex + 1])
    // hvcC-style length prefixes actually seen on the wire are 4; accept
    // the 1...4 range the box format allows and refuse anything else.
    guard (1 ... 4).contains(nalLen), count > 0, count <= MirrorHEVCDecoder.maxParameterSetCount else { return nil }
    var offset = 2
    var result: [Data] = []
    for _ in 0 ..< count {
      guard d.count >= offset + 2 else { return nil }
      let len = (Int(d[d.startIndex + offset]) << 8) | Int(d[d.startIndex + offset + 1])
      offset += 2
      guard len > 0, d.count >= offset + len else { return nil }
      result.append(d.subdata(in: (d.startIndex + offset) ..< (d.startIndex + offset + len)))
      offset += len
    }
    guard offset == d.count else { return nil }
    nalUnitHeaderLength = nalLen
    sets = result
  }
}

/// The owned decoded-pixel handoff: one hardware-decoded picture with the
/// immutable identity bound at admission. `buffer` is a retained reference
/// the consumer may hold; it must never modify the pixels (the decompressor
/// may still reference them). `generation`/`sequence` let the future surface
/// revalidate before display: pixels whose generation is not current are
/// stale and must be dropped, never shown.
struct MirrorHEVCDecodedPixel {
  var buffer: CVPixelBuffer
  var size: MirrorGeometry.Size
  var sequence: UInt64
  var generation: UInt64
}

/// Minimum real HEVC decoder for the mirror module (A2 slice, round 2/3).
///
/// What it ports from native, and nothing more:
/// - kind 0 applies parameter sets into a `CMVideoFormatDescription`
///   (HEVCDisplayView.apply: dedupe by encoded bytes, new generation +
///   session invalidation on change, wait-for-keyframe until the first
///   decode; SampleGate.beginNewFormat/beginNewGrant: one counter bumped
///   by every grant/format/failure invalidation).
/// - kind 1 validates one length-prefixed HEVC access unit and prepares
///   exactly the sample HEVCDisplayView.enqueue makes (CMBlockBuffer +
///   CMSampleBufferCreateReady + DisplayImmediately), then submits it to a
///   cached VTDecompressionSession with asynchronous decompression, like
///   the display layer native decodes through — never the synchronous
///   one-frame thumbnail path (KeyframePicture is a tile-preview decoder:
///   "made for one frame", never the live path).
/// - admission binds immutable identity: sequence, grant/format
///   generation, admitted size, and the installed callbacks. Publication
///   rechecks sequence liveness, generation currency, and the
///   admission-timestamped deadline, then delivers outside the serial
///   queue — a late, revoked, or expired completion can never surface or
///   misattribute another share's callbacks (SampleGate: drain only for
///   the live generation).
/// - accepted/decoded/displayed stay separated: `submitPayload` reports
///   admission synchronously; `onDecodedPixel` delivers the owned buffer;
///   display confirmation belongs to the future surface owner, which
///   revalidates `generation` before showing. `onFirstFrame` /
///   `onPictureSizeChanged` fire only from a delivered decode, for the
///   existing `MirrorFrameDecoder` seam.
/// - stale pixels are cleared on revoke: flush, clear, and format failure
///   atomically bump the generation, invalidate the session, and nil the
///   cached pixel and size, so no read can certify a retired picture.
/// - recovery uses the header's actual keyframe flag: deltas never admit
///   while waiting; every decode failure, expiry, or format-less wait asks
///   again through the single throttled gate (1/s per interruption).
/// - bounded work: ported payload caps, per-access-unit NAL cap, set-count
///   cap, decoded-dimension cap, at most `maxInflightFrames` concurrent
///   decodes (overflow declines at admission, like SampleGate overflow
///   drops + recovery), one serial state queue, and a per-frame deadline
///   from admission enforced at publication plus a reaper.
///
/// Narrow handoff to the existing seams (the writer attaches these later;
/// this file edits no other file):
/// - conforms to `MirrorFrameDecoder`, so `MirrorSession(decoder:)` takes
///   it with no session change; the session's generation guard stays the
///   outer one.
/// - `submitPayload(_:kind:isKeyframe:)` is the production entry: the
///   writer parses the 14-byte StreamHeader and forwards kind + payload +
///   the header's actual `isKeyframe` flag. `MirrorTransport.onMessage`
///   carries kind + payload only today, so the legacy `decode(_:kind:)`
///   applies kind 0 and declines kind 1 (counted in
///   `droppedFramesMissingFlag`) rather than guess the flag.
/// - share lifecycle for the writer: `clear()` before the share-start write
///   (re-arms first-frame), `flushForNewGrant()` on a grant change (waits
///   for the next keyframe without re-arming, so a mid-share resize
///   arrives as `onPictureSizeChanged`). A new share without `clear()`
///   can never complete (fail-closed, no mock success).
/// - `onDecodedPixel` is the owned-buffer handoff for the future
///   surface owner (which drops non-current generations and reports
///   display itself); `onNeedsKeyframe` is the kind-44 sender hook
///   (writer binds it to `transport.send(kind: .keyframeRequest, …)`).
///
/// Threading: all state lives on the private serial `work` queue; teardown
/// (`VTDecompressionSessionInvalidate`) runs there too, never on the
/// caller's thread. Submission is synchronous but brief (validation +
/// submit); callbacks fire on the separate serial `callbacks` queue and
/// must not be assumed re-entrant-safe by callers, though re-entering the
/// decoder from them no longer deadlocks (`MirrorSession` already hops
/// them to the main actor).
final class MirrorHEVCDecoder: MirrorFrameDecoder {
  /// Ported caps (StreamMessage.maxFramePayload / maxOtherHostPayload).
  static let maxFramePayload = 32 << 20
  static let maxParameterSetsPayload = 4 << 20
  /// Local safety bounds for this slice.
  static let maxParameterSetCount = 32
  static let maxNALsPerAccessUnit = 256
  static let maxImageDimension = 8192
  /// Native SampleGate bounds retained decode input at 16 samples / 8 MiB;
  /// in-flight hardware decodes are costlier, so this slice admits fewer.
  static let maxInflightFrames = 4
  /// Deadline per admitted frame, measured from admission (never from
  /// submission return). Enforced at publication and by a reaper.
  static let frameDeadline: TimeInterval = 1.0
  static let keyframeRequestInterval: TimeInterval = 1.0

  /// Existing seam: kept for `MirrorSession`; fed only from delivered
  /// decodes (see publish), never from admission.
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)?
  var onFirstFrame: ((MirrorGeometry.Size) -> Void)?
  /// Owned-pixel handoff for the future surface owner.
  var onDecodedPixel: ((MirrorHEVCDecodedPixel) -> Void)?
  /// Handoff: bound by the writer to the kind-44 send. Throttled here.
  var onNeedsKeyframe: (() -> Void)?

  /// The latest delivered picture's stream size. Nil until a real decode
  /// delivers, and nil again after any revoke: a size read never certifies
  /// a retired picture.
  var pictureSize: MirrorGeometry.Size? { work.sync { latestPixelOnQueue?.size } }
  /// The latest delivered owned pixel, or nil when revoked/never decoded.
  var latestPixel: MirrorHEVCDecodedPixel? { work.sync { latestPixelOnQueue } }

  /// Test/read-only state. Backed by `work`; safe to read off-queue.
  var isWaitingForKeyframe: Bool { work.sync { waitingForKeyframe } }
  var hasFormat: Bool { work.sync { format != nil } }
  var currentGeneration: UInt64 { work.sync { generation } }
  var inflightCount: Int { work.sync { inflight.count } }
  var keyframeRequests: Int { work.sync { _keyframeRequests } }
  var droppedFramesMissingFlag: Int { work.sync { _droppedFramesMissingFlag } }
  var declinedFrames: Int { work.sync { _declinedFrames } }
  var admittedFrames: Int { work.sync { _admittedFrames } }
  var decodedFrames: Int { work.sync { _decodedFrames } }
  var droppedStaleCompletions: Int { work.sync { _droppedStaleCompletions } }
  var expiredCompletions: Int { work.sync { _expiredCompletions } }

  private let work = DispatchQueue(label: "appshare.mirror.hevc-decode")
  private let callbacks = DispatchQueue(label: "appshare.mirror.hevc-callbacks")

  /// Immutable identity bound at admission and rechecked at publication.
  private struct Admitted {
    let sequence: UInt64
    let generation: UInt64
    let admittedAt: Date
    let deadline: Date
    let size: MirrorGeometry.Size
    let onDecodedPixel: ((MirrorHEVCDecodedPixel) -> Void)?
    let onFirstFrame: ((MirrorGeometry.Size) -> Void)?
    let onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)?
  }

  private var inflight: [UInt64: Admitted] = [:]
  private var format: CMVideoFormatDescription?
  private var session: VTDecompressionSession?
  private var lastParameterSetsData: Data?
  private var nalLength = 4
  private var waitingForKeyframe = true
  private var generation: UInt64 = 0
  private var nextSequence: UInt64 = 0
  private var armedForFirstFrame = true
  private var latestPixelOnQueue: MirrorHEVCDecodedPixel?
  private var lastDecodedSize: MirrorGeometry.Size?
  private var lastKeyframeRequest = Date.distantPast
  private var _keyframeRequests = 0
  private var _droppedFramesMissingFlag = 0
  private var _declinedFrames = 0
  private var _admittedFrames = 0
  private var _decodedFrames = 0
  private var _droppedStaleCompletions = 0
  private var _expiredCompletions = 0

  // MARK: - MirrorFrameDecoder seam (narrow handoff)

  @discardableResult
  func decode(_ data: Data, kind: MirrorWireKind) -> Bool {
    switch kind {
    case .parameterSets:
      return applyParameterSets(data)
    case .frame:
      // The header's isKeyframe flag has no slot on MirrorTransport.onMessage
      // yet: decline rather than decode a delta as a keyframe or vice versa.
      work.sync { _droppedFramesMissingFlag += 1 }
      return false
    default:
      return false
    }
  }

  /// The production entry: admission is synchronous (true = admitted for
  /// async decode, false = declined and never decoded). Decoded pixels and
  /// size signals arrive later on the callbacks queue, only for frames that
  /// pass the publication gate.
  @discardableResult
  func submitPayload(_ data: Data, kind: MirrorWireKind, isKeyframe: Bool) -> Bool {
    switch kind {
    case .parameterSets:
      return applyParameterSets(data)
    case .frame:
      return work.sync { submitFrameOnQueue(data, isKeyframe: isKeyframe) }
    default:
      work.sync { _declinedFrames += 1 }
      return false
    }
  }

  func requestKeyframe() async {
    work.sync { askForKeyframeOnQueue() }
  }

  // MARK: - Generation-scoped revoke

  /// Retires the current grant/format atomically: bumps the generation,
  /// tears the session down on the work queue (never the caller), and
  /// clears cached pixels, so in-flight completions publish as stale and
  /// no read certifies the retired picture. In-flight slots stay tabled;
  /// the publication gate drops them by generation.
  private func revokeOnQueue(dropFormat: Bool) {
    generation &+= 1
    invalidateSessionOnQueue()
    latestPixelOnQueue = nil
    lastDecodedSize = nil
    if dropFormat {
      format = nil
      lastParameterSetsData = nil
    }
    waitingForKeyframe = true
  }

  /// A new grant on the same format: keep the decoder description, drop the
  /// picture, wait for the next keyframe. Never re-arms onFirstFrame: the
  /// share's readiness already fired.
  func flushForNewGrant() {
    work.sync { revokeOnQueue(dropFormat: false) }
  }

  /// A new share generation: forget the format too and re-arm first-frame.
  /// The writer calls this before the share-start write; it is the only
  /// path that lets the next real decode complete a share.
  func clear() {
    work.sync {
      revokeOnQueue(dropFormat: true)
      armedForFirstFrame = true
    }
  }

  // MARK: - Kind 0 (ported from apply)

  @discardableResult
  func applyParameterSets(_ data: Data) -> Bool {
    work.sync { applyOnQueue(data) }
  }

  private func applyOnQueue(_ data: Data) -> Bool {
    guard data.count <= Self.maxParameterSetsPayload,
          let ps = MirrorHEVCParameterSets(encoded: data),
          !ps.sets.isEmpty, ps.sets.allSatisfy({ !$0.isEmpty })
    else {
      revokeOnQueue(dropFormat: true)
      return false
    }
    // Repeats of the current sets keep playing (no new format, no flush).
    if data == lastParameterSetsData, format != nil { return true }
    // Build the format description (KeyframePicture.formatDescription).
    let buffers = ps.sets.map { set -> UnsafeMutablePointer<UInt8> in
      let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
      set.copyBytes(to: p, count: set.count)
      return p
    }
    defer { buffers.forEach { $0.deallocate() } }
    var desc: CMVideoFormatDescription?
    let pointers = buffers.map { UnsafePointer($0) }
    let sizes = ps.sets.map(\.count)
    let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
      allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers,
      parameterSetSizes: sizes, nalUnitHeaderLength: Int32(ps.nalUnitHeaderLength),
      extensions: nil, formatDescriptionOut: &desc)
    guard status == noErr, let desc else {
      revokeOnQueue(dropFormat: true)
      return false
    }
    // Bound the codec allocation the wire can request: real Mac streams
    // stay within display sizes; anything larger fails closed here.
    let dims = CMVideoFormatDescriptionGetDimensions(desc)
    guard dims.width > 0, dims.height > 0,
          dims.width <= Self.maxImageDimension, dims.height <= Self.maxImageDimension
    else {
      revokeOnQueue(dropFormat: true)
      return false
    }
    // Retire the old grant/format first so a racing completion can never
    // publish under the new generation, then install the new description.
    revokeOnQueue(dropFormat: false)
    format = desc
    lastParameterSetsData = data
    nalLength = ps.nalUnitHeaderLength
    return true
  }

  // MARK: - Kind 1 admission (ported from enqueue, async)

  /// Synchronous admission gate. True means the frame was submitted for
  /// asynchronous hardware decode; its result — or its drop — is reported
  /// later through the publication gate, never inline.
  private func submitFrameOnQueue(_ data: Data, isKeyframe: Bool) -> Bool {
    guard let desc = format else {
      _declinedFrames += 1
      // No format to decode with: if a picture is due, ask (throttled) so
      // the host's repeated parameter sets can restart the stream.
      if waitingForKeyframe { askForKeyframeOnQueue() }
      return false
    }
    guard !data.isEmpty, data.count <= Self.maxFramePayload else {
      _declinedFrames += 1
      return false
    }
    // Deltas decode to nothing while the picture waits for its keyframe;
    // the actual header flag (not a NAL sniff) decides, and the drop asks
    // again through the single throttled gate.
    if waitingForKeyframe, !isKeyframe {
      _declinedFrames += 1
      askForKeyframeOnQueue()
      return false
    }
    guard isValidAccessUnit(data, nalLength: nalLength) else {
      _declinedFrames += 1
      return false
    }
    // Backlog policy: decline at admission instead of queueing without
    // bound (SampleGate overflow drops + keyframe recovery, minus the
    // layout-ack half that stays with the future surface owner).
    guard inflight.count < Self.maxInflightFrames else {
      _declinedFrames += 1
      return false
    }
    guard let sample = makeSample(data, format: desc) else {
      _declinedFrames += 1
      return false
    }
    if session == nil { session = makeSession(format: desc) }
    guard let vt = session else {
      _declinedFrames += 1
      waitingForKeyframe = true
      askForKeyframeOnQueue()
      return false
    }
    let now = Date()
    let admitted = Admitted(
      sequence: nextSequence, generation: generation,
      admittedAt: now, deadline: now.addingTimeInterval(Self.frameDeadline),
      size: sizeOfFormat(desc),
      onDecodedPixel: onDecodedPixel,
      onFirstFrame: onFirstFrame,
      onPictureSizeChanged: onPictureSizeChanged)
    nextSequence &+= 1
    inflight[admitted.sequence] = admitted
    _admittedFrames += 1
    // The reaper runs from the admission timestamp: a frame the decoder
    // never answers for still releases its in-flight slot within the bound.
    let seq = admitted.sequence
    work.asyncAfter(deadline: .now() + Self.frameDeadline) { [weak self] in
      self?.expireOnQueue(seq)
    }
    var info = VTDecodeInfoFlags()
    let submit = VTDecompressionSessionDecodeFrame(
      vt, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression],
      infoFlagsOut: &info
    ) { [weak self] status, flags, image, _, _ in
      // Never publish inline: only route to the state queue, where the
      // generation gate runs. Synchronous or late, the result is checked
      // there against the admission identity.
      self?.handleDecodeResult(
        sequence: seq, status: status,
        image: flags.contains(.frameDropped) ? nil : image)
    }
    guard submit == noErr else {
      // The session refused the frame: break it so the next admitted
      // keyframe rebuilds, and wait for a keyframe like checkLayer's flush.
      inflight.removeValue(forKey: seq)
      invalidateSessionOnQueue()
      waitingForKeyframe = true
      askForKeyframeOnQueue()
      return false
    }
    return true
  }

  /// VT-thread entry: store nothing, decide nothing — hand the result to
  /// the state queue. The captured image is retained by this hop until
  /// publication runs or the hop is dropped with a dead decoder.
  private func handleDecodeResult(sequence seq: UInt64, status: OSStatus, image: CVImageBuffer?) {
    work.async { [weak self] in
      self?.publishOnQueue(sequence: seq, status: status, image: image)
    }
  }

  /// The single publication gate. Drops stale (revoked), expired (past the
  /// admission deadline), and failed decodes without signals; delivers only
  /// a current-generation success, outside the serial queue.
  private func publishOnQueue(sequence seq: UInt64, status: OSStatus, image: CVImageBuffer?) {
    guard let admitted = inflight.removeValue(forKey: seq) else {
      // Reaped at its deadline, or revoked and already drained: a late
      // completion that must never surface.
      _droppedStaleCompletions += 1
      return
    }
    guard admitted.generation == generation else {
      // Revoked after admission (flush/clear/apply/failure): retired pixels
      // stay retired.
      _droppedStaleCompletions += 1
      return
    }
    guard Date() <= admitted.deadline else {
      _expiredCompletions += 1
      if waitingForKeyframe { askForKeyframeOnQueue() }
      return
    }
    guard status == noErr, let image else {
      waitingForKeyframe = true
      askForKeyframeOnQueue()
      return
    }
    // Real successful decode: the only place pixels and size signals
    // originate. Armed (fresh share): complete readiness once, then disarm.
    // Live share: a changed size updates through onPictureSizeChanged; an
    // unchanged one resumes silently with its owned pixel.
    let pixel = MirrorHEVCDecodedPixel(
      buffer: image, size: admitted.size, sequence: seq, generation: admitted.generation)
    let previous = lastDecodedSize
    latestPixelOnQueue = pixel
    lastDecodedSize = admitted.size
    _decodedFrames += 1
    waitingForKeyframe = false
    let fireFirst: Bool
    if armedForFirstFrame {
      armedForFirstFrame = false
      fireFirst = true
    } else {
      fireFirst = false
    }
    let fireSize = !fireFirst && previous != admitted.size
    callbacks.async {
      admitted.onDecodedPixel?(pixel)
      if fireFirst {
        admitted.onFirstFrame?(admitted.size)
      } else if fireSize {
        admitted.onPictureSizeChanged?(admitted.size)
      }
    }
  }

  /// Deadline reaper: a slot the decoder never answered for releases its
  /// in-flight budget within the bound. A later completion for it lands in
  /// the stale branch of the publication gate.
  private func expireOnQueue(_ seq: UInt64) {
    guard inflight.removeValue(forKey: seq) != nil else { return }
    _expiredCompletions += 1
    if waitingForKeyframe { askForKeyframeOnQueue() }
  }

  // MARK: - Keyframe ask (ported from checkLayer's onNeedsKeyframe)

  /// Single throttled recovery gate. Hops out before invoking: never called
  /// back under the state queue's serialization.
  private func askForKeyframeOnQueue() {
    let now = Date()
    guard now.timeIntervalSince(lastKeyframeRequest) >= Self.keyframeRequestInterval else { return }
    lastKeyframeRequest = now
    _keyframeRequests += 1
    let cb = onNeedsKeyframe
    callbacks.async { cb?() }
  }

  // MARK: - Primitives

  private func sizeOfFormat(_ desc: CMVideoFormatDescription) -> MirrorGeometry.Size {
    let d = CMVideoFormatDescriptionGetDimensions(desc)
    return MirrorGeometry.Size(width: Double(d.width), height: Double(d.height))
  }

  /// Strict walk of one length-prefixed access unit (hvcC style): every
  /// NAL length must land inside the payload, at least one NAL, nothing
  /// trailing, count capped so one frame is bounded work.
  private func isValidAccessUnit(_ data: Data, nalLength: Int) -> Bool {
    var offset = 0
    var count = 0
    let total = data.count
    while offset < total {
      guard total - offset >= nalLength else { return false }
      var len = 0
      for i in 0 ..< nalLength {
        len = (len << 8) | Int(data[data.startIndex + offset + i])
      }
      guard len > 0, len <= total - offset - nalLength else { return false }
      offset += nalLength + len
      count += 1
      if count > Self.maxNALsPerAccessUnit { return false }
    }
    return count > 0
  }

  /// Exactly the sample HEVCDisplayView.enqueue makes: block memory,
  /// replaced bytes, one ready sample, DisplayImmediately. The header's
  /// keyframe flag gates admission and recovery; frame type itself comes
  /// from the bitstream, as in native.
  private func makeSample(_ data: Data, format desc: CMVideoFormatDescription) -> CMSampleBuffer? {
    let count = data.count
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(
      allocator: nil, memoryBlock: nil, blockLength: count, blockAllocator: nil,
      customBlockSource: nil, offsetToData: 0, dataLength: count, flags: 0,
      blockBufferOut: &block) == noErr, let block,
      CMBlockBufferAssureBlockMemory(block) == noErr
    else { return nil }
    let replaced = data.withUnsafeBytes { raw -> OSStatus in
      guard let base = raw.baseAddress else { return -1 }
      return CMBlockBufferReplaceDataBytes(
        with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
    }
    guard replaced == noErr else { return nil }
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
    var size = count
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReady(
      allocator: nil, dataBuffer: block, formatDescription: desc, sampleCount: 1,
      sampleTimingEntryCount: 1, sampleTimingArray: &timing,
      sampleSizeEntryCount: 1, sampleSizeArray: &size,
      sampleBufferOut: &sample) == noErr, let sample
    else { return nil }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as NSArray?,
       let first = attachments.firstObject as? NSMutableDictionary
    {
      first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
    }
    return sample
  }

  private func makeSession(format desc: CMVideoFormatDescription) -> VTDecompressionSession? {
    let attributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
    ]
    var made: VTDecompressionSession?
    let status = VTDecompressionSessionCreate(
      allocator: nil, formatDescription: desc, decoderSpecification: nil,
      imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
      decompressionSessionOut: &made)
    guard status == noErr, let made else { return nil }
    return made
  }

  /// Blocking teardown stays on the state queue, never on the caller
  /// (Round 1 held it inline on the submit path). The decoder is owned by
  /// the session for the share lifetime; explicit clear()/flush paths run
  /// this, so deinit performs no teardown of its own.
  private func invalidateSessionOnQueue() {
    if let s = session {
      VTDecompressionSessionInvalidate(s)
      session = nil
    }
  }
}
