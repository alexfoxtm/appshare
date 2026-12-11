import Foundation

/// The ingress from the live socket adapter into the decoder and surface.
///
/// The traveling `PictureGrant` is captured once at wire-header admission by
/// `MirrorLiveSocket` and carried in every `MirrorLivePicture` through
/// payload reads into this sink. This ingress never rereads a newer grant:
/// `MirrorIngressAdmission` holds the attached grant, `ingest` drops any
/// frame whose traveling grant no longer equals it (an A-body arriving after
/// a B-attach, for kind 0 and kind 1 alike), and the decoder rechecks the
/// tag atomically at admission — so the check racing the replacement still
/// drops at the decoder. Admitted frames keep the callbacks captured at
/// admission, so an in-flight A completion can never be retagged to B: it
/// delivers with A's tag and the surface rejects it once B is attached.
///
/// Threading: the sink entry is invoked on the adapter ingest path. Decode
/// submission runs on the decoder state queue (`submitPayload` serializes
/// admission there); pixel delivery runs on the decoder callbacks queue. No
/// ingress state lives on the main actor or under a session lock. The owned
/// ACK hops to the main actor only after the surface driver confirms an
/// actual layer assignment under current ownership, exactly once per
/// assignment.
///
/// Keyframe recovery: `onNeedsKeyframe` is the grant-bound gate sender for
/// the originating whole grant. The handoff owner injects the downstream
/// (future owned-link kind-44 write, authorized again at irreversible write
/// admission); the gate drops fires from retired grants. Nothing else is
/// ever sent from it, and no socket code changes here.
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

  /// Inject the downstream kind-44 sender (test hook / future owned-link
  /// write). The gate still binds every fire to the originating grant.
  func setKeyframeSender(_ sender: (() -> Void)?) {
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

  /// Bind decoder callbacks for one share. Runs inside `openShare`'s
  /// critical section before `startWrite` in the future wiring; the grant
  /// is attached before any frame of the share can admit.
  func attachForGrant(_ grant: MirrorSession.PictureGrant) {
    let tag = MirrorPictureSurface.tag(grant)
    admission.attach(tag: tag)
    surface.attach(tag: tag) { [weak self] ack in
      self?.ack(ack)
    }
    decoder.attachForShare(
      onDecodedPixel: { [weak self] pixel in
        self?.deliver(pixel: pixel, tag: tag)
      },
      onFirstFrame: nil,
      onPictureSizeChanged: nil,
      onNeedsKeyframe: gate.sender(for: tag),
      grantTag: tag)
  }

  /// Conditional revoke: a stale teardown carrying an old grant returns
  /// false and changes nothing — it can neither flush the replacement's
  /// decoder work nor clear its surface.
  @discardableResult
  func revoke(expected: MirrorSession.PictureGrant) -> Bool {
    let tag = MirrorPictureSurface.tag(expected)
    guard admission.revoke(expected: tag) else { return false }
    decoder.flushForNewGrant()
    _ = surface.revoke(expected: tag)
    return true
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

  private func deliver(pixel: MirrorHEVCDecodedPixel, tag: MirrorPictureGrantTag) {
    // The tag travels with the admission (captured at attach, stored per
    // admitted frame): never reread, never retagged. The surface driver
    // decides acceptance; the ACK fires from its assignment confirm.
    surface.renderOffer(pixel: pixel, tag: tag)
  }

  private func ack(_ ack: MirrorRenderDriver.Ack) {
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
/// attaches the traveling grant before `startWrite`, and revokes on stop.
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
    // Future kind-44 sender: owner-bound at send time by the session's
    // owned write, gated here to the originating grant. Inactive today: no
    // link exists, so the injected sender is absent and gate fires drop.
    // It must never send any other kind.
    let sink = ingress.makeSink()
    return Made(decoder: decoder, surface: surface, ingress: ingress, sink: sink)
  }
}
