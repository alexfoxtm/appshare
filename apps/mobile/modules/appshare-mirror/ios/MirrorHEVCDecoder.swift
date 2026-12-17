import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// Round 3 (final writer round). Ports the native hardware live-path design
// from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/HEVCDisplayView.swift (apply/enqueue/checkLayer:
//     format dedupe, sample preparation, wait-for-keyframe at keyframe
//     enqueue, flush + wait-for-keyframe + ask on interruption)
//   vendor/sill/iOSClient/KeyframePicture.swift (formatDescription/
//     sampleBuffer/decode: one frame through a VTDecompressionSession)
//   vendor/sill/Sources/StreamProtocol/StreamMessage.swift (StreamMessageKind,
//     StreamHeader, ParameterSets)
//   vendor/sill/iOSClient/StreamFit.swift (SampleGate: (grant, format)
//     generations, bounded pending, overflow drops + keyframe recovery)
// No UIKit/Expo import, so the simulator-SDK typecheck and the macOS harness
// cover this file.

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
///
/// `crop` is the visible picture inside the buffer, in top-left pixel
/// coordinates, and `size` is its size: the codec aligns its buffers, so the
/// buffer alone is not the picture (see `MirrorGeometry.cleanPicture`). The
/// consumer draws only `crop` and reports only `size`.
struct MirrorHEVCDecodedPixel {
  var buffer: CVPixelBuffer
  var crop: MirrorGeometry.Rect
  var size: MirrorGeometry.Size
  var sequence: UInt64
  var generation: UInt64
}

/// Minimum real HEVC decoder for the mirror module (A2 slice, round 3/3).
///
/// What it ports from native, and nothing more:
/// - kind 0 applies parameter sets into a `CMVideoFormatDescription`
///   (HEVCDisplayView.apply: dedupe by encoded bytes, new generation +
///   session invalidation on change; SampleGate.beginNewFormat/Grant: one
///   counter retired by every grant/format/failure invalidation).
/// - kind 1 validates one length-prefixed HEVC access unit and prepares
///   exactly the sample HEVCDisplayView.enqueue makes (CMBlockBuffer +
///   CMSampleBufferCreateReady + DisplayImmediately), then submits it to a
///   cached VTDecompressionSession with asynchronous decompression, like
///   the display layer native decodes through.
/// - the wait clears at keyframe *admission* (native enqueue), so the
///   follow-on delta chain is admitted in order behind the accepted IDR
///   instead of being dropped; a separate armed marker tracks readiness.
///   A chain epoch (bumped at keyframe admission and on every entry to
///   waiting, stored per admission) owns the wait: publication never clears
///   it, and completion-side failures change it only when their epoch is
///   still current, so an older IDR completing after a newer decline cannot
///   reopen the chain and an old failure cannot close a newer one.
/// - admission binds immutable identity: sequence, grant/format generation,
///   keyframe flag, monotonic deadline, and the installed callbacks.
///   Publication rechecks sequence liveness, generation
///   currency, and the deadline; delivery rechecks generation again at take
///   and at signal time — a late, revoked, or expired completion can never
///   surface pixels or readiness, nor misattribute another share's
///   callbacks (SampleGate: drain only for the live generation).
/// - accepted/decoded/displayed stay separated: `submitPayload` reports
///   admission synchronously; `onDecodedPixel` delivers the owned buffer on
///   the callbacks queue through a bounded latest-wins push (one pending
///   slot, one push per callbacks block then re-enqueue so signals and
///   asks interleave; a stale take keeps the loop alive instead of jamming
///   it; backlog coalesces, counted); display confirmation belongs to the
///   surface owner. `onFirstFrame` / `onPictureSizeChanged` fire from a
///   single coalesced signal slot (latest wins), each gated on a
///   still-current generation at fire time: only surface acceptance signals
///   drawn, and readiness is decode-only until the surface confirms.
/// - stale pixels are retired on revoke: flush keeps the last image and
///   size (native checkLayer keeps the shown image on same-format flush)
///   but retires their generation tag, so no read certifies them as
///   current; clear and format failure nil the cached pixel and size.
///   In-flight slots are swept at retire (counted stale/expired) and never
///   freed by the deadline alone: a timed-out job still owned by VT keeps
///   its budget until its callback drains or the session is retired.
/// - recovery uses the header's actual keyframe flag (never a sniff):
///   overload, malformed units, decode failures, and expiries all re-enter
///   waiting and ask again through one throttled, per-owner gate (1/s; a
///   new owner is never rate-limited by a retired one, and asks retired
///   before delivery are discarded, counted).
/// - bounded work: ported payload caps, per-access-unit NAL cap, set-count
///   cap, decoded-dimension and area caps validated against the actual
///   buffer (not the description), at most `maxInflightFrames` concurrent
///   VT submissions with exact outstanding-work accounting (charged admitted
///   sequences, released once per draining callback, retained through
///   revoke so the cap spans detached sessions), at most one pending pixel
///   push, one coalesced signal slot, one coalesced ask slot, one serial
///   state queue, and a single monotonic admission deadline enforced at
///   publication and by the reaper through one shared epoch-aware decision:
///   only a still-current chain retires the session, like checkLayer
///   instead of silently freeing.
///
/// Threading contract (exact): all state lives on the private serial
/// `work` queue. Public calls block the caller only for brief bounded
/// serialization (validation, sample copy, VT submit); session teardown
/// (`VTDecompressionSessionInvalidate`) is detached and runs on `work`
/// after the caller returns, never on it. Callbacks fire on the separate
/// serial `callbacks` queue and must not be assumed re-entrant-safe by
/// callers, though re-entering the decoder from them no longer deadlocks.
/// The writer MUST call from a transport I/O queue, never from view
/// layout, the main actor, or any lock the session holds while awaiting
/// these calls (`MirrorSession` already hops decoder callbacks to the main
/// actor; the decoder itself never hops there).
///
/// Narrow handoff to the existing seams — the writer attaches these later;
/// this file edits no other file:
/// - conforms to `MirrorFrameDecoder`, so `MirrorSession(decoder:)` takes
///   it with no session change; the session's generation guard stays the
///   outer one.
/// - `submitPayload(_:kind:isKeyframe:)` is the production entry, called
///   from a non-main transport/render queue: the writer parses the 14-byte
///   StreamHeader and forwards kind + payload + the header's actual
///   `isKeyframe` flag. `MirrorTransport.onMessage` carries kind + payload
///   only today, so the legacy `decode(_:kind:)` applies kind 0 and
///   declines kind 1 (counted in `droppedFramesMissingFlag`).
/// - share lifecycle for the writer, inside `openShare`'s critical section
///   before `startWrite`: ONE call to `attachForShare(...)` binds all four
///   callbacks and clears atomically (a new share without it can never
///   complete: fail-closed). `flushForNewGrant()` on a regrant (image
///   retained, generation retired). A transport-level grant/source fence
///   must keep pre-grant frames from reaching a re-armed decoder.
/// - `onDecodedPixel` is the owned-buffer handoff for the future surface
///   owner (drop non-current generations; pull `latestPixel` as fallback;
///   confirm display itself and only then treat the share as drawn).
/// - `onNeedsKeyframe` is the kind-44 sender hook (writer binds it to
///   `transport.send(kind: .keyframeRequest, …)`; throttled per owner here,
///   retired asks discarded before delivery).
final class MirrorHEVCDecoder: MirrorFrameDecoder, MirrorRecoveryReporting {
  /// Ported caps (StreamMessage.maxFramePayload / maxOtherHostPayload).
  static let maxFramePayload = 32 << 20
  static let maxParameterSetsPayload = 4 << 20
  /// Local safety bounds for this slice.
  static let maxParameterSetCount = 32
  static let maxNALsPerAccessUnit = 256
  /// The byte caps never bound codec allocation, so the actual decoded
  /// buffer is validated against these as well.
  static let maxImageDimension = 8192
  /// Native SampleGate bounds retained decode input at 16 samples / 8 MiB;
  /// in-flight hardware decodes are costlier, so this slice admits fewer.
  static let maxInflightFrames = 4
  /// At most one pending + one in-delivery pixel push; backlog coalesces
  /// to latest (counted), so a stalled consumer retains at most two
  /// buffers beyond the `latestPixel` cache (which aliases the newest).
  static let maxUndeliveredPushes = 1
  /// Deadline per admitted frame, measured monotonically from admission.
  /// Enforced at publication; the reaper revokes past it (invalidate +
  /// wait + ask), like checkLayer, instead of silently freeing the slot.
  static let frameDeadline: TimeInterval = 1.0
  static let keyframeRequestInterval: TimeInterval = 1.0

  /// Existing seam: kept for `MirrorSession`; fed only from delivered
  /// keyframe decodes whose generation is still current at fire time.
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)? {
    get { work.sync { _onPictureSizeChanged } }
    set { work.sync { _onPictureSizeChanged = newValue } }
  }

  var onFirstFrame: ((MirrorGeometry.Size) -> Void)? {
    get { work.sync { _onFirstFrame } }
    set { work.sync { _onFirstFrame = newValue } }
  }

  /// Owned-pixel handoff for the future surface owner.
  var onDecodedPixel: ((MirrorHEVCDecodedPixel) -> Void)? {
    get { work.sync { _onDecodedPixel } }
    set { work.sync { _onDecodedPixel = newValue } }
  }

  /// Handoff: bound by the writer to the kind-44 send. Throttled per owner
  /// here; retired asks are discarded before delivery.
  var onNeedsKeyframe: (() -> Void)? {
    get { work.sync { _onNeedsKeyframe } }
    set { work.sync { _onNeedsKeyframe = newValue } }
  }

  /// The latest delivered picture's stream size, from the actual decoded
  /// buffer. Nil until a real decode delivers, and nil again after a
  /// clear/format-failure revoke; a same-format flush retains it (native
  /// keeps the shown image) with a retired generation tag on `latestPixel`.
  var pictureSize: MirrorGeometry.Size? { work.sync { latestPixelOnQueue?.size } }
  /// The latest delivered owned pixel, or nil when revoked/never decoded.
  /// A generation older than `currentGeneration` is retired: drop it.
  var latestPixel: MirrorHEVCDecodedPixel? { work.sync { latestPixelOnQueue } }

  /// Test/read-only state. Backed by `work`; safe to read off-queue.
  var isWaitingForKeyframe: Bool { work.sync { waitingForKeyframe } }
  var hasFormat: Bool { work.sync { format != nil } }
  /// Monotonic admission counter (control-writer fence, 331 control).
  var admissionSequence: UInt64 { work.sync { nextSequence } }
  var currentGeneration: UInt64 { work.sync { generation } }
  var inflightCount: Int { work.sync { inflight.count } }
  var outstandingDecodeCount: Int { work.sync { outstandingDecodes } }
  var chainEpochCount: UInt64 { work.sync { chainEpoch } }
  var attachedGrantTag: MirrorPictureGrantTag? { work.sync { attachedGrant } }
  var keyframeRequests: Int { work.sync { _keyframeRequests } }
  var retiredAsksDiscarded: Int { work.sync { _retiredAsksDiscarded } }
  var droppedFramesMissingFlag: Int { work.sync { _droppedFramesMissingFlag } }
  var declinedFrames: Int { work.sync { _declinedFrames } }
  var admittedFrames: Int { work.sync { _admittedFrames } }
  var decodedFrames: Int { work.sync { _decodedFrames } }
  var pushedPixels: Int { work.sync { _pushedPixels } }
  var coalescedDrops: Int { work.sync { _coalescedDrops } }
  var droppedStaleCompletions: Int { work.sync { _droppedStaleCompletions } }
  var expiredCompletions: Int { work.sync { _expiredCompletions } }

  private let work = DispatchQueue(label: "appshare.mirror.hevc-decode")
  private let callbacks = DispatchQueue(label: "appshare.mirror.hevc-callbacks")

  /// Immutable identity bound at admission and rechecked at publication
  /// and at delivery. `chainEpoch` owns the wait: admission bumps it for a
  /// new keyframe chain and recovery bumps it when entering wait, so a
  /// completion from an older chain can never reopen or close a newer one.
  private struct Admitted {
    let sequence: UInt64
    let generation: UInt64
    let chainEpoch: UInt64
    let grantTag: MirrorPictureGrantTag?
    let isKeyframe: Bool
    let deadline: DispatchTime
    var expired: Bool
    let onDecodedPixel: ((MirrorHEVCDecodedPixel) -> Void)?
    let onFirstFrame: ((MirrorGeometry.Size) -> Void)?
    let onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)?
  }

  /// Bounded pixel push: one pending slot, latest wins, plus the single
  /// delivery in flight. Seam signals travel separately per publication
  /// (buffer-free, rare), so coalescing pixels can never lose readiness.
  private struct PendingPush {
    let pixel: MirrorHEVCDecodedPixel
    let chainEpoch: UInt64
    let isKeyframe: Bool
    let onDecodedPixel: ((MirrorHEVCDecodedPixel) -> Void)?
  }

  private var inflight: [UInt64: Admitted] = [:]
  private var format: CMVideoFormatDescription?
  private var session: VTDecompressionSession?
  private var detachedSessions: [VTDecompressionSession] = []
  private var lastParameterSetsData: Data?
  private var nalLength = 4
  private var waitingForKeyframe = true
  private var generation: UInt64 = 0
  private var chainEpoch: UInt64 = 0
  private var nextSequence: UInt64 = 0
  /// VT submissions accepted and not yet completed, tracked by exact
  /// admitted sequence. Inserted only when VT accepts a frame; removed
  /// exactly once per accepted frame when its callback drains (including
  /// stale/retired drains). Never cleared by revoke, so the cap spans
  /// retirements. The set (not a bare counter) proves the draining callback
  /// owns a charge: callbacks for never-charged sequences change nothing.
  private var outstandingSequences: Set<UInt64> = []
  private var outstandingDecodes: Int { outstandingSequences.count }
  /// Once any grant has ever been bound, untagged submissions fail closed
  /// even while no grant is currently attached (e.g. between flush and
  /// re-attach). The legacy untagged path only admits on decoders that
  /// never bound a grant.
  private var grantBindingEverUsed = false
  /// Traveling grant bound at `attachForShare`, rechecked atomically at
  /// every kind 0/1 admission. A payload whose header-captured grant no
  /// longer equals this tag (a body arriving after a replacement) is
  /// dropped before it can enter the replacement or retag it. Nil means no
  /// grant binding (legacy/fixture path): only untagged submissions admit.
  private var attachedGrant: MirrorPictureGrantTag?
  private var armedForFirstFrame = true
  private var latestPixelOnQueue: MirrorHEVCDecodedPixel?
  private var lastDeliveredSize: MirrorGeometry.Size?
  private var pendingPush: PendingPush?
  private var pushScheduled = false
  /// Coalesced keyframe signal: one slot, latest wins. Each keyframe
  /// publication refreshes it instead of queueing a new block, so a blocked
  /// pixel push can never accumulate unbounded signal jobs.
  private struct PendingSignal {
    let generation: UInt64
    let size: MirrorGeometry.Size
    let first: ((MirrorGeometry.Size) -> Void)?
    let sized: ((MirrorGeometry.Size) -> Void)?
  }

  private var pendingSignal: PendingSignal?
  private var signalScheduled = false
  private var lastAskAt = DispatchTime(uptimeNanoseconds: 0)
  private var lastAskGeneration: UInt64?
  private var deferredAskChain: UInt64?
  /// Coalesced keyframe ask: one slot, latest chain wins. Each recovery
  /// event refreshes it instead of queueing a block per decline, so a
  /// blocked consumer can never retain old asks and their closures.
  private struct PendingAsk {
    let generation: UInt64
    let chainEpoch: UInt64
    let callback: (() -> Void)?
  }

  private var pendingAsk: PendingAsk?
  private var askScheduled = false
  private var _onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)?
  private var _onFirstFrame: ((MirrorGeometry.Size) -> Void)?
  private var _onDecodedPixel: ((MirrorHEVCDecodedPixel) -> Void)?
  private var _onNeedsKeyframe: (() -> Void)?
  private var _keyframeRequests = 0
  private var _retiredAsksDiscarded = 0
  private var _droppedFramesMissingFlag = 0
  private var _declinedFrames = 0
  private var _admittedFrames = 0
  private var _decodedFrames = 0
  private var _pushedPixels = 0
  private var _coalescedDrops = 0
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

  /// Exact grant gate shared by both media kinds: the traveling tag must
  /// equal the attached tag, and once any grant has ever been bound an
  /// untagged payload fails closed even while detached.
  private func grantMatches(_ traveling: MirrorPictureGrantTag?) -> Bool {
    guard traveling == attachedGrant else { return false }
    if traveling == nil, grantBindingEverUsed { return false }
    return true
  }

  /// The production entry: admission is synchronous (true = admitted for
  /// async decode, false = declined and never decoded). Decoded pixels and
  /// size signals arrive later on the callbacks queue, only for frames that
  /// pass the publication and delivery gates. The traveling `grantTag` is
  /// the header-captured grant; it must equal the attached grant or the
  /// payload drops before admission.
  @discardableResult
  func submitPayload(_ data: Data, kind: MirrorWireKind, isKeyframe: Bool, grantTag: MirrorPictureGrantTag? = nil) -> Bool {
    switch kind {
    case .parameterSets:
      return applyParameterSets(data, grantTag: grantTag)
    case .frame:
      return work.sync { submitFrameOnQueue(data, isKeyframe: isKeyframe, grantTag: grantTag) }
    default:
      work.sync { _declinedFrames += 1 }
      return false
    }
  }

  func requestKeyframe() async {
    work.sync { askForKeyframeOnQueue() }
  }

  /// The one writer call that binds callbacks and re-arms a share together,
  /// atomically on the state queue: run it inside `openShare`'s critical
  /// section before `startWrite`, so a frame can never be admitted between
  /// the bind and the clear and misattribute another share's readiness.
  func attachForShare(
    onDecodedPixel: ((MirrorHEVCDecodedPixel) -> Void)?,
    onFirstFrame: ((MirrorGeometry.Size) -> Void)?,
    onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)?,
    onNeedsKeyframe: (() -> Void)?,
    grantTag: MirrorPictureGrantTag? = nil
  ) {
    work.sync {
      _onDecodedPixel = onDecodedPixel
      _onFirstFrame = onFirstFrame
      _onPictureSizeChanged = onPictureSizeChanged
      _onNeedsKeyframe = onNeedsKeyframe
      revokeOnQueue(dropFormat: true)
      attachedGrant = grantTag
      if grantTag != nil { grantBindingEverUsed = true }
      armedForFirstFrame = true
    }
  }

  /// Exact teardown of the decoder attachment: only tears down when the
  /// expected grant is still the attached one. A stale teardown for an
  /// already-replaced attachment returns false and changes nothing — it
  /// can neither sweep the replacement's in-flight work nor clear its
  /// binding. This is the decoder half of the lifecycle owner's conditional
  /// revoke; the ingress checks admission first so all three latches
  /// (admission, decoder, surface) retire the same exact registration.
  @discardableResult
  func invalidateAttachment(expected: MirrorPictureGrantTag?) -> Bool {
    work.sync {
      guard attachedGrant == expected else { return false }
      // A nil expectation only matches a detached decoder; with the
      // ever-used latch it still fails closed for untagged submissions.
      revokeOnQueue(dropFormat: true)
      attachedGrant = nil
      return true
    }
  }

  // MARK: - Generation-scoped revoke

  /// Retires the current grant/format atomically: bumps the generation,
  /// detaches the session for off-caller teardown, sweeps in-flight slots
  /// (expired ones count expired, the rest stale — none of them can ever
  /// surface), and re-enters waiting. The sweep is what makes revoke
  /// deterministic: it does not wait for VT's late callbacks.
  private func revokeOnQueue(dropFormat: Bool) {
    generation &+= 1
    chainEpoch &+= 1
    // Note: the grant binding (`attachedGrant`) is owned by share
    // lifecycle only (`attachForShare` sets it; `flushForNewGrant` and
    // `clear` clear it). Same-share recovery — expiry, format replacement,
    // decode failure — preserves the binding so the healed keyframe under
    // the same grant still admits. Only a new attach or an explicit
    // grant-scoped flush/clear changes who may submit.
    detachSessionOnQueue()
    for (_, admitted) in inflight {
      if admitted.expired { _expiredCompletions += 1 } else { _droppedStaleCompletions += 1 }
    }
    inflight.removeAll()
    // Outstanding VT work is NOT cleared here: detached sessions still own
    // their submissions until their callbacks drain (counted stale there),
    // so the cap spans retirements.
    if dropFormat {
      format = nil
      lastParameterSetsData = nil
      latestPixelOnQueue = nil
    }
    // A same-format flush retains the last image and size (native keeps
    // the shown image on flush); only the generation tag retires, so the
    // surface owner drops it on revalidation. A clear/format failure
    // retires the picture itself: no read certifies it afterwards.
    waitingForKeyframe = true
  }

  /// A new grant on the same format: keep the decoder description and the
  /// shown image, drop in-flight work, wait for the next keyframe. Never
  /// re-arms onFirstFrame: the share's readiness already fired. Clears the
  /// grant binding: nothing admits again until the new grant attaches.
  func flushForNewGrant() {
    work.sync {
      revokeOnQueue(dropFormat: false)
      attachedGrant = nil
    }
  }

  /// A new share generation: forget the format and the picture too, and
  /// re-arm first-frame. Prefer `attachForShare` (bind + clear together);
  /// this bare form keeps the installed callbacks. Clears the grant
  /// binding: nothing admits again until the next attach.
  func clear() {
    work.sync {
      revokeOnQueue(dropFormat: true)
      attachedGrant = nil
      armedForFirstFrame = true
    }
  }

  // MARK: - Kind 0 (ported from apply)

  @discardableResult
  func applyParameterSets(_ data: Data, grantTag: MirrorPictureGrantTag? = nil) -> Bool {
    work.sync { applyOnQueue(data, grantTag: grantTag) }
  }

  private func applyOnQueue(_ data: Data, grantTag: MirrorPictureGrantTag?) -> Bool {
    // Exact grant gate (kind 0): a body arriving after a replacement (A
    // after B) drops here. No revoke, no wait change, no ask: it is another
    // grant's bytes, not a break in this chain — and revoking would kill
    // the replacement's format.
    guard grantMatches(grantTag) else {
      _droppedStaleCompletions += 1
      return false
    }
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
  /// later through the publication and delivery gates, never inline. The
  /// wait clears at keyframe admission (native enqueue), so the follow-on
  /// delta chain is admitted in order behind the accepted IDR.
  private func submitFrameOnQueue(_ data: Data, isKeyframe: Bool, grantTag: MirrorPictureGrantTag?) -> Bool {
    // Exact grant gate (kind 1): serialized with attach/replacement on the
    // state queue, so an A-body check racing a B-attach still drops at the
    // admission below. No wait change, no ask: another grant's frame is not
    // a break in this chain.
    guard grantMatches(grantTag) else {
      _droppedStaleCompletions += 1
      return false
    }
    guard let desc = format else {
      _declinedFrames += 1
      // No format to decode with: if a picture is due, ask (throttled) so the
      // host's repeated parameter sets can restart the stream.
      if waitingForKeyframe { askForKeyframeOnQueue() }
      return false
    }
    guard !data.isEmpty, data.count <= Self.maxFramePayload else {
      _declinedFrames += 1
      enterWaitingAndAskOnQueue()
      return false
    }
    if waitingForKeyframe, !isKeyframe {
      _declinedFrames += 1
      // No keyframe accepted yet: the chain has no reference. Ask again
      // through the single throttled gate.
      askForKeyframeOnQueue()
      return false
    }
    guard isValidAccessUnit(data, nalLength: nalLength) else {
      _declinedFrames += 1
      enterWaitingAndAskOnQueue()
      return false
    }
    // Backlog policy: decline at admission instead of queueing without
    // bound (SampleGate overflow drops + keyframe recovery). The declined
    // chain re-syncs on the asked keyframe. The cap spans detached
    // sessions: outstanding VT work is retained through revoke until its
    // callback drains.
    guard inflight.count < Self.maxInflightFrames,
      outstandingDecodes < Self.maxInflightFrames
    else {
      _declinedFrames += 1
      enterWaitingAndAskOnQueue()
      return false
    }
    guard let sample = makeSample(data, format: desc) else {
      _declinedFrames += 1
      enterWaitingAndAskOnQueue()
      return false
    }
    if session == nil { session = makeSession(format: desc) }
    guard let vt = session else {
      _declinedFrames += 1
      enterWaitingAndAskOnQueue()
      return false
    }
    let admittedChain = isKeyframe ? chainEpoch &+ 1 : chainEpoch
    if isKeyframe { chainEpoch = admittedChain }
    let admitted = Admitted(
      sequence: nextSequence, generation: generation, chainEpoch: admittedChain,
      grantTag: grantTag,
      isKeyframe: isKeyframe,
      deadline: .now() + Self.frameDeadline,
      expired: false,
      onDecodedPixel: _onDecodedPixel,
      onFirstFrame: _onFirstFrame,
      onPictureSizeChanged: _onPictureSizeChanged)
    nextSequence &+= 1
    inflight[admitted.sequence] = admitted
    if isKeyframe { waitingForKeyframe = false }
    // The reaper runs from the admission timestamp. It revokes (invalidate
    // + wait + ask) instead of silently freeing the slot: a timed-out job
    // VT still owns keeps its budget until its callback drains or the
    // session is retired.
    let seq = admitted.sequence
    work.asyncAfter(deadline: admitted.deadline) { [weak self] in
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
      // The session refused the frame (the header states the queued block
      // will not be called): VT holds no work, so the slot frees here —
      // break the session so the next admitted keyframe rebuilds, and
      // recover through the waiting gate.
      inflight.removeValue(forKey: seq)
      detachSessionOnQueue()
      enterWaitingAndAskOnQueue()
      return false
    }
    outstandingSequences.insert(seq)
    _admittedFrames += 1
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

  /// Shared overdue decision for the reaper and the late-publish path: only
  /// a still-current chain in a still-current generation may retire the
  /// session. Anything older drops its own slot (counted expired) and leaves
  /// the new chain alone. Pure so the offline harness exercises both
  /// orderings deterministically; both call sites run on the state queue.
  static func revokeForOverdueDecision(
    admittedGeneration: UInt64, admittedChain: UInt64,
    currentGeneration: UInt64, currentChain: UInt64
  ) -> Bool {
    admittedGeneration == currentGeneration && admittedChain == currentChain
  }

  private func shouldRevokeForOverdue(_ admitted: Admitted) -> Bool {
    Self.revokeForOverdueDecision(
      admittedGeneration: admitted.generation, admittedChain: admitted.chainEpoch,
      currentGeneration: generation, currentChain: chainEpoch)
  }

  /// The single publication gate. Drops missing (reaped/retired), revoked,
  /// expired, and failed decodes; delivers only a current-generation
  /// success to the state cache and the bounded push. The actual decoded
  /// buffer — not the description — is validated and reported. Admission
  /// owns the wait: success never clears it here (native enqueue owns it),
  /// and completion-side failures change it only when their chain epoch is
  /// still current. Charges release by exact admitted sequence: a callback
  /// for a never-charged sequence changes no accounting.
  private func publishOnQueue(sequence seq: UInt64, status: OSStatus, image: CVImageBuffer?) {
    guard let admitted = inflight.removeValue(forKey: seq) else {
      // Reaped at the deadline, retired by a revoke, or refused at submit:
      // a late completion that must never surface. Releases the charge only
      // when this exact sequence owns one (a refused submit never charged,
      // so a stray callback for it changes no accounting).
      _ = outstandingSequences.remove(seq)
      _droppedStaleCompletions += 1
      return
    }
    _ = outstandingSequences.remove(seq)
    guard admitted.generation == generation else {
      // Revoked after admission (flush/clear/apply/failure): retired pixels
      // stay retired.
      if admitted.expired { _expiredCompletions += 1 } else { _droppedStaleCompletions += 1 }
      return
    }
    guard DispatchTime.now() <= admitted.deadline else {
      // Past the monotonic admission deadline while still pending: count
      // expired. Only a still-current chain retires the session — an
      // overdue completion from an older chain (queued before the timer but
      // running after the deadline) must never revoke the newer chain.
      // Either way the healed keyframe is asked for under the current chain.
      _expiredCompletions += 1
      if shouldRevokeForOverdue(admitted) {
        revokeOnQueue(dropFormat: false)
      }
      askForKeyframeOnQueue()
      return
    }
    guard status == noErr, let image else {
      // A failed decode re-enters waiting only when its chain is still
      // current: an old chain's failure must not close a newer IDR chain,
      // and a newer failure must not reopen it. Either way it asks.
      if admitted.chainEpoch == chainEpoch {
        enterWaitingAndAskOnQueue()
      } else {
        askForKeyframeOnQueue()
        _droppedStaleCompletions += 1
      }
      return
    }
    // Validate the actual buffer: positive, within the allocation bound,
    // area-bounded. A nonconforming buffer fails closed like a decode
    // failure instead of certifying a size it does not have.
    let w = CVPixelBufferGetWidth(image)
    let h = CVPixelBufferGetHeight(image)
    // The codec aligns its buffers, so the buffer is not the picture: the
    // format's clean aperture is (see MirrorGeometry.cleanPicture). A
    // missing aperture is the whole buffer; an unusable one fails closed
    // here like a nonconforming buffer. Android reads the codec's crop
    // bounds by the same rule.
    let aperture = format.map { desc -> MirrorGeometry.Rect in
      let clean = CMVideoFormatDescriptionGetCleanAperture(desc, originIsAtTopLeft: true)
      return MirrorGeometry.Rect(
        x: Double(clean.origin.x), y: Double(clean.origin.y),
        width: Double(clean.size.width), height: Double(clean.size.height))
    }
    guard w > 0, h > 0,
          w <= Self.maxImageDimension, h <= Self.maxImageDimension,
          h <= Self.maxImageDimension * Self.maxImageDimension / max(w, 1),
          w * h <= Self.maxImageDimension * Self.maxImageDimension,
          let crop = MirrorGeometry.cleanPicture(
            coded: MirrorGeometry.Size(width: Double(w), height: Double(h)),
            aperture: aperture)
    else {
      if admitted.chainEpoch == chainEpoch {
        enterWaitingAndAskOnQueue()
      } else {
        askForKeyframeOnQueue()
        _droppedStaleCompletions += 1
      }
      return
    }
    // A completion from a broken chain must not publish: its reference is
    // gone (a decline bumped the epoch after it was admitted). Keyframes
    // from the current chain publish; deltas from a broken chain drop.
    // The current keyframe pixel itself is self-contained, so it still
    // publishes when its epoch is current.
    guard admitted.chainEpoch == chainEpoch else {
      _droppedStaleCompletions += 1
      return
    }
    // Real successful decode: the only place pixels and size originate.
    // The wait stays owned by admission (native enqueue): publication never
    // clears it, so an older IDR completing after a newer decline cannot
    // reopen the chain. The pending push keeps the highest sequence:
    // same-chain output completing out of order can never replace a newer
    // pending pixel with an older one.
    let size = MirrorGeometry.Size(width: crop.width, height: crop.height)
    let pixel = MirrorHEVCDecodedPixel(
      buffer: image, crop: crop, size: size, sequence: seq, generation: admitted.generation)
    latestPixelOnQueue = pixel
    _decodedFrames += 1
    if let cur = pendingPush {
      _coalescedDrops += 1
      if cur.pixel.sequence >= seq {
        return
      }
    }
    pendingPush = PendingPush(
      pixel: pixel, chainEpoch: admitted.chainEpoch, isKeyframe: admitted.isKeyframe,
      onDecodedPixel: admitted.onDecodedPixel)
    if !pushScheduled {
      pushScheduled = true
      callbacks.async { [weak self] in self?.runPushOnCallbacks() }
    }
    if admitted.isKeyframe {
      // Coalesce signals: one slot, latest wins. A blocked pixel push can
      // no longer accumulate unbounded signal jobs or starve asks.
      pendingSignal = PendingSignal(
        generation: admitted.generation, size: size,
        first: admitted.onFirstFrame, sized: admitted.onPictureSizeChanged)
      if !signalScheduled {
        signalScheduled = true
        callbacks.async { [weak self] in self?.runSignalOnCallbacks() }
      }
    }
  }

  /// Bounded pixel push: at most one pending slot plus the delivery in
  /// flight; newer publications coalesce onto the slot (counted, highest
  /// sequence wins). One push per callbacks block, then re-enqueue: signals
  /// and asks queued on the same serial queue interleave instead of starving
  /// behind a replenished push loop. The take rechecks generation and chain
  /// currency, and a stale take keeps the loop alive instead of jamming it:
  /// a revoke — or a chain break after publication — between publish and
  /// delivery drops the retired pixel and schedules the next pending one.
  private func runPushOnCallbacks() {
    let taken: PendingPush? = work.sync {
      guard let taken = pendingPush else {
        pushScheduled = false
        return nil
      }
      pendingPush = nil
      guard taken.pixel.generation == generation, taken.chainEpoch == chainEpoch else {
        _droppedStaleCompletions += 1
        return nil
      }
      _pushedPixels += 1
      return taken
    }
    if let taken {
      taken.onDecodedPixel?(taken.pixel)
    }
    // After one delivery (or one stale drop), re-enqueue only when more
    // work actually arrived; otherwise release the scheduled flag. The
    // second gate handles a publish that landed during delivery. The flag
    // is still set on the `more` path (it is only cleared on an empty
    // take), so no re-set is needed.
    let more: Bool = work.sync {
      if pendingPush != nil {
        return true
      }
      pushScheduled = false
      return false
    }
    if more {
      callbacks.async { [weak self] in self?.runPushOnCallbacks() }
    }
  }

  /// Single coalesced signal block. Takes the latest pending signal, fires
  /// it once under the generation gate, then re-enqueues only when a newer
  /// keyframe refreshed the slot during the fire.
  private func runSignalOnCallbacks() {
    let signal: PendingSignal? = work.sync {
      guard let signal = pendingSignal else {
        signalScheduled = false
        return nil
      }
      pendingSignal = nil
      return signal
    }
    if let signal {
      fireKeyframeSignals(
        generation: signal.generation, size: signal.size,
        first: signal.first, sized: signal.sized)
    }
    let more: Bool = work.sync {
      if pendingSignal != nil {
        return true
      }
      signalScheduled = false
      return false
    }
    // The flag is still set on the `more` path (cleared only on an empty
    // take), so the loop re-queues without re-setting it.
    if more {
      callbacks.async { [weak self] in self?.runSignalOnCallbacks() }
    }
  }

  /// Seam signals fire per keyframe publication but only for a generation
  /// still current at fire time: a revoke between publish and fire
  /// suppresses readiness and size (counted stale), so only surface
  /// acceptance can signal drawn and reentrancy cannot report retired
  /// readiness. Armed disarms only on an actually fired first-frame.
  private func fireKeyframeSignals(
    generation gen: UInt64, size: MirrorGeometry.Size,
    first: ((MirrorGeometry.Size) -> Void)?,
    sized: ((MirrorGeometry.Size) -> Void)?
  ) {
    let fire: Bool = work.sync {
      guard generation == gen else {
        _droppedStaleCompletions += 1
        return false
      }
      if armedForFirstFrame {
        armedForFirstFrame = false
        lastDeliveredSize = size
        return true
      }
      return false
    }
    if fire {
      first?(size)
      return
    }
    let resize: Bool = work.sync {
      guard generation == gen else { return false }
      if lastDeliveredSize != size {
        lastDeliveredSize = size
        return true
      }
      return false
    }
    if resize { sized?(size) }
  }

  /// Deadline reaper: a slot VT never answered for retires the session
  /// (invalidate + wait + ask) instead of silently freeing budget — but
  /// only through the shared overdue decision, so an older chain's deadline
  /// firing after a newer chain started only drops its own slot (counted
  /// expired) and never revokes the new chain. The timed-out job keeps its
  /// outstanding charge until its callback drains or the retire sweep below
  /// removes it.
  private func expireOnQueue(_ seq: UInt64) {
    guard let admitted = inflight[seq] else { return }
    guard shouldRevokeForOverdue(admitted) else {
      inflight.removeValue(forKey: seq)
      _expiredCompletions += 1
      return
    }
    inflight[seq]?.expired = true
    revokeOnQueue(dropFormat: false)
    askForKeyframeOnQueue()
  }

  private func enterWaitingAndAskOnQueue() {
    waitingForKeyframe = true
    chainEpoch &+= 1
    askForKeyframeOnQueue()
  }

  // MARK: - Keyframe ask (ported from checkLayer's onNeedsKeyframe)

  /// Single throttled recovery gate, per current owner and chain: a new
  /// generation is never rate-limited by a retired one. Asks coalesce to
  /// one slot (latest chain wins); delivery fires only when the ask's
  /// generation and chain are still current, otherwise it is discarded,
  /// counted, and never sent. The ingress binds the fired callback to the
  /// originating grant, so a retired chain's ask can never emit for the
  /// replacement.
  private func askForKeyframeOnQueue() {
    let now = DispatchTime.now()
    let deadline = lastAskAt + Self.keyframeRequestInterval
    if lastAskGeneration == generation, now < deadline {
      // A failed recovery IDR can be the last frame on a static desktop.
      // Keep one wakeup for the throttle window, targeting the latest failed chain.
      guard waitingForKeyframe else { return }
      let scheduled = deferredAskChain != nil
      deferredAskChain = chainEpoch
      guard !scheduled else { return }
      work.asyncAfter(deadline: deadline) { [weak self, generation, lastAskAt] in
        guard let self, self.generation == generation, self.lastAskAt == lastAskAt else { return }
        let chain = self.deferredAskChain
        self.deferredAskChain = nil
        guard self.waitingForKeyframe, self.chainEpoch == chain else { return }
        self.askForKeyframeOnQueue()
      }
      return
    }
    deferredAskChain = nil
    lastAskGeneration = generation
    lastAskAt = now
    _keyframeRequests += 1
    pendingAsk = PendingAsk(generation: generation, chainEpoch: chainEpoch, callback: _onNeedsKeyframe)
    if !askScheduled {
      askScheduled = true
      callbacks.async { [weak self] in self?.runAskOnCallbacks() }
    }
  }

  /// Single coalesced ask block. Takes the latest pending ask, fires it
  /// only when its generation and chain are still current, then re-enqueues
  /// only when a newer recovery refreshed the slot during the fire.
  private func runAskOnCallbacks() {
    let ask: PendingAsk? = work.sync {
      guard let ask = pendingAsk else {
        askScheduled = false
        return nil
      }
      pendingAsk = nil
      return ask
    }
    if let ask {
      let current: Bool = work.sync { generation == ask.generation && chainEpoch == ask.chainEpoch }
      if current {
        ask.callback?()
      } else {
        work.sync { _retiredAsksDiscarded += 1 }
      }
    }
    let more: Bool = work.sync {
      if pendingAsk != nil {
        return true
      }
      askScheduled = false
      return false
    }
    // The flag is still set on the `more` path (cleared only on an empty
    // take), so the loop re-queues without re-setting it.
    if more {
      callbacks.async { [weak self] in self?.runAskOnCallbacks() }
    }
  }

  // MARK: - Primitives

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

  /// Session teardown detaches synchronously (fast: pointer move + sweep
  /// accounting) and invalidates on the state queue after the caller
  /// returns — teardown never blocks the caller. The decoder is owned by
  /// the session for the share lifetime with explicit clear()/flush paths;
  /// deinit performs no teardown of its own (the SDK auto-invalidates at
  /// last release, nondeterministically — do not rely on it).
  private func detachSessionOnQueue() {
    if let s = session {
      session = nil
      detachedSessions.append(s)
      work.async { [weak self] in self?.drainDetachedSessionsOnQueue() }
    }
  }

  private func drainDetachedSessionsOnQueue() {
    let old = detachedSessions
    detachedSessions.removeAll()
    for s in old { VTDecompressionSessionInvalidate(s) }
  }
}
