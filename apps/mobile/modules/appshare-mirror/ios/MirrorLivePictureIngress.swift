import Foundation

/// The ingress from the live socket adapter into the decoder and surface.
///
/// The traveling `PictureGrant` is captured once at wire-header admission by
/// `MirrorLiveSocket` and carried in every `MirrorLivePicture` through
/// payload reads into this sink. This ingress is the single lifecycle owner
/// of the ACK sink: hosting the view neither installs nor clears it, so the
/// attach order (bind-then-host or host-then-bind) cannot disable the ACK.
/// It never rereads a newer grant: `MirrorIngressAdmission` holds the
/// attached (tag, nonce); `ingest` drops any frame whose traveling grant no
/// longer equals it (an A-body arriving after a B-attach, for kind 0 and
/// kind 1 alike), and the decoder rechecks the tag atomically at admission
/// — so the check racing the replacement still drops at the decoder.
/// Admitted frames keep the callbacks captured at admission, so an in-flight
/// A completion can never retag to B: it delivers with A's tag and nonce,
/// and the driver rejects it once B is attached.
///
/// Threading and ordering: `attachForGrant` and `revoke` are the ownership
/// transitions and run on main, serialized with the surface's main-thread
/// layer work. The layer clear happens synchronously inside those
/// transitions — no delayed block can blank a replacement (F2). Teardown is
/// conditional on the exact retiring registration: admission, decoder
/// (`invalidateAttachment`) and surface (`revoke(expectedTag:expectedNonce:)`)
/// all compare the expected (tag, nonce) before touching anything, so a
/// stale teardown for an already-replaced attachment changes nothing. Decode
/// submission runs on the decoder state queue; pixel delivery runs on the
/// decoder callbacks queue. No ingress state lives under a session lock.
/// The owned ACK hops to the main actor only after the driver confirms an
/// actual layer assignment for the still-current attachment, exactly once
/// per assignment.
///
/// Keyframe recovery: `onNeedsKeyframe` is the gate sender bound to the
/// originating whole attachment. The handoff owner injects the downstream —
/// the future immutable link writer, which checks the passed (tag, nonce)
/// again at serialized write admission; a replacement link never receives a
/// retired ask. The downstream sends nothing else, and nothing today (no
/// socket changes here).
final class MirrorLivePictureIngress {
  private let admission = MirrorIngressAdmission()
  private let gate: MirrorKeyframeGate
  private let decoder: MirrorHEVCDecoder
  private let surface: MirrorPictureSurface
  private weak var session: MirrorSession?

  init(decoder: MirrorHEVCDecoder, surface: MirrorPictureSurface, session: MirrorSession) {
    self.decoder = decoder
    self.surface = surface
    self.session = session
    self.gate = MirrorKeyframeGate(admission: admission)
  }

  /// Inject the downstream kind-44 writer (test hook / future owned-link
  /// write). The gate still binds every fire to the originating attachment.
  func setKeyframeSender(_ sender: ((MirrorPictureGrantTag, UInt64) -> Void)?) {
    gate.setDownstream(sender)
  }

  /// Build the adapter sink. The grant closure captures the session's
  /// current grant for the link owner at header admission; the accept
  /// closure carries that exact grant through decode.
  func makeSink() -> MirrorLivePictureSink {
    MirrorLivePictureSink(
      grant: { [weak session] owner in
        session?.pictureGrant(owner: owner)
      },
      accept: { [weak self] picture in
        self?.ingest(picture)
      })
  }

  /// Bind one share: admission, surface (with the single ack sink) and
  /// decoder, in order, before `startWrite` in the future wiring. Idempotent
  /// for the currently attached grant: rebinding it keeps the existing
  /// attachment (same nonce, watermark, image and sink).
  @MainActor
  func attachForGrant(_ grant: MirrorSession.PictureGrant) {
    let tag = MirrorPictureSurface.tag(grant)
    if let current = admission.current(), current.tag == tag { return }
    let binding = admission.attach(tag: tag)
    surface.attach(tag: tag, nonce: binding.nonce) { [weak self] ack in
      self?.ack(ack)
    }
    decoder.attachForShare(
      onDecodedPixel: { [weak self] pixel in
        self?.deliver(pixel: pixel, tag: tag, nonce: binding.nonce)
      },
      onFirstFrame: nil,
      onPictureSizeChanged: nil,
      onNeedsKeyframe: gate.sender(for: binding),
      grantTag: tag)
  }

  /// Conditional teardown of the exact retiring registration: admission,
  /// decoder attachment and surface all compare the expected (tag, nonce)
  /// first. A stale teardown for an already-replaced attachment returns
  /// false and changes nothing — it can neither sweep the replacement's
  /// decoder work nor clear its surface.
  @MainActor
  @discardableResult
  func revoke(expected: MirrorSession.PictureGrant, expectedNonce: UInt64) -> Bool {
    let tag = MirrorPictureSurface.tag(expected)
    guard admission.isCurrent(tag: tag, nonce: expectedNonce) else { return false }
    guard decoder.invalidateAttachment(expected: tag) else { return false }
    _ = admission.revoke(expectedTag: tag, expectedNonce: expectedNonce)
    _ = surface.revoke(expectedTag: tag, expectedNonce: expectedNonce)
    return true
  }

  /// Current attachment for the lifecycle owner to carry into cleanup.
  @MainActor
  func currentBinding() -> (grant: MirrorSession.PictureGrant, nonce: UInt64)? {
    guard let binding = admission.current() else { return nil }
    let grant = MirrorSession.PictureGrant(
      owner: binding.tag.owner, generation: binding.tag.generation, scope: binding.tag.scope)
    return (grant, binding.nonce)
  }

  private func ingest(_ picture: MirrorLivePicture) {
    // The exact traveling grant, converted once from the header-captured
    // session grant. The real header flag travels in `inbound.isKeyframe`:
    // never inferred from NAL types.
    let traveling = MirrorPictureGrantTag(
      owner: picture.grant.owner, generation: picture.grant.generation, scope: picture.grant.scope)
    guard admission.shouldAdmit(traveling: traveling) else { return }
    let inbound = picture.inbound
    _ = decoder.submitPayload(
      inbound.payload, kind: inbound.kind, isKeyframe: inbound.isKeyframe, grantTag: traveling)
  }

  private func deliver(pixel: MirrorHEVCDecodedPixel, tag: MirrorPictureGrantTag, nonce: UInt64) {
    // The tag and nonce travel with the admission (captured at attach,
    // stored per admitted frame): never reread, never retagged. The driver
    // decides acceptance; the ACK fires from its assignment confirm.
    surface.renderOffer(pixel: pixel, tag: tag, nonce: nonce)
  }

  private func ack(_ ack: MirrorRenderDriver.Ack) {
    // Revalidate the attachment at delivery, after leaving driver
    // serialization: only the still-current attachment may settle the share.
    // A revoked or replaced attachment's assignment never ACKs.
    guard admission.isCurrent(tag: ack.grant, nonce: ack.nonce) else { return }
    let grant = MirrorSession.PictureGrant(
      owner: ack.grant.owner, generation: ack.grant.generation, scope: ack.grant.scope)
    let size = ack.size
    let sequence = ack.sequence
    Task { @MainActor [weak session] in
      session?.surfaceAccepted(grant, sequence: sequence, size: size)
    }
  }
}

/// Scoped factory and handoff for the later integration round. Not called
/// by any production path today: `MirrorSessionStore` still builds
/// `UnavailableFrameDecoder` and no transport is assigned, so the live
/// switch stays absent. The integration round calls `make` once per share,
/// attaches the traveling grant before `startWrite`, and revokes the exact
/// registration on stop.
enum MirrorLiveHandoff {
  struct Made {
    let decoder: MirrorHEVCDecoder
    let surface: MirrorPictureSurface
    let ingress: MirrorLivePictureIngress
    let sink: MirrorLivePictureSink
  }

  @MainActor
  static func make(session: MirrorSession) -> Made {
    let decoder = MirrorHEVCDecoder()
    let surface = MirrorPictureSurface()
    let ingress = MirrorLivePictureIngress(decoder: decoder, surface: surface, session: session)
    // Future kind-44 writer: owner-bound at send time by the session's
    // owned link, gated here to the originating attachment and authorized
    // again at irreversible write admission. Inactive today: no link
    // exists, so the injected sender is absent and gate fires drop. It must
    // never send any other kind.
    let sink = ingress.makeSink()
    return Made(decoder: decoder, surface: surface, ingress: ingress, sink: sink)
  }
}
