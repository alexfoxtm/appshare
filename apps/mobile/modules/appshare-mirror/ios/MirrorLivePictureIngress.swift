import Foundation

/// The ingress from the live socket adapter into the decoder and surface.
///
/// The traveling `PictureGrant` is captured once at wire-header admission by
/// `MirrorLiveSocket` and carried in every `MirrorLivePicture` through
/// payload reads into this sink. This ingress never rereads a newer grant
/// at the sink: admission, decode and acceptance all use the traveling
/// grant. A regrant or revoke that lands after admission cannot redirect
/// the in-flight frame; the surface policy rejects it on grant mismatch.
///
/// Threading: the sink entry is invoked on the adapter ingest path. Decode
/// submission runs on the decoder state queue (`submitPayload` serializes
/// briefly there); pixel delivery runs on the decoder callbacks queue. No
/// ingress state lives on the main actor or under a session lock. The owned
/// ACK (`surfaceAccepted`) hops to the main actor only after the surface
/// actually accepted the current-tagged pixel, exactly once per acceptance.
///
/// Keyframe recovery: `onNeedsKeyframe` is bound by the handoff to a
/// future owner-bound kind-44 send only. Nothing else is sent from it.
final class MirrorLivePictureIngress {
  private let decoder: MirrorHEVCDecoder
  private let surface: MirrorPictureSurface
  private weak var session: MirrorSession?

  init(decoder: MirrorHEVCDecoder, surface: MirrorPictureSurface, session: MirrorSession) {
    self.decoder = decoder
    self.surface = surface
    self.session = session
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
  /// critical section before `startWrite` in the future wiring; the surface
  /// grant is attached here so no frame is admitted before the bind.
  func attachForGrant(_ grant: MirrorSession.PictureGrant, onNeedsKeyframe: (() -> Void)?) {
    let tag = MirrorPictureGrantTag(owner: grant.owner, generation: grant.generation, scope: grant.scope)
    surface.attach(tag: tag)
    decoder.attachForShare(
      onDecodedPixel: { [weak self] pixel in
        self?.deliver(pixel: pixel, grant: grant, tag: tag)
      },
      onFirstFrame: nil,
      onPictureSizeChanged: nil,
      onNeedsKeyframe: onNeedsKeyframe)
  }

  func revoke() {
    decoder.flushForNewGrant()
    surface.revoke()
  }

  private func ingest(_ picture: MirrorLivePicture) {
    // The real header flag travels in `inbound.isKeyframe`: never inferred
    // from NAL types. Submission is synchronous admission only; decode
    // completes asynchronously on the decoder queues.
    let inbound = picture.inbound
    _ = decoder.submitPayload(inbound.payload, kind: inbound.kind, isKeyframe: inbound.isKeyframe)
  }

  private func deliver(pixel: MirrorHEVCDecodedPixel, grant: MirrorSession.PictureGrant, tag: MirrorPictureGrantTag) {
    // Surface ownership decides: only the current surface owner consuming
    // the tagged pixel may trigger readiness. Stale or out-of-order pixels
    // are dropped here, never ACKed.
    guard surface.offer(pixel: pixel, tag: tag) else { return }
    let size = pixel.size
    let sequence = pixel.sequence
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
    // owned write. Inactive today: no link exists, so this closure never
    // sends. It must never send any other kind.
    let sink = ingress.makeSink()
    return Made(decoder: decoder, surface: surface, ingress: ingress, sink: sink)
  }
}
