import Foundation

/// Owns the decoder, surface and admission for one session across host moves
/// and reconnects. The session explicitly publishes binding changes. A nil
/// header grant while a switch is pending leaves the current binding intact.
final class MirrorLivePictureIngress {
  private let admission = MirrorIngressAdmission()
  private let gate: MirrorKeyframeGate
  private let decoder: MirrorHEVCDecoder
  private let surface: MirrorPictureSurface
  private weak var session: MirrorSession?

  @MainActor
  fileprivate init?(decoder: MirrorHEVCDecoder, surface: MirrorPictureSurface, session: MirrorSession) {
    self.decoder = decoder
    self.surface = surface
    self.session = session
    self.gate = MirrorKeyframeGate(admission: admission)
    gate.setDownstream { [weak self] tag, nonce in
      Task { @MainActor [weak self] in
        guard let self, self.admission.isCurrent(tag: tag, nonce: nonce) else { return }
        self.session?.requestKeyframe(origin: Self.grant(tag)) { [weak self] in
          self?.admission.isCurrent(tag: tag, nonce: nonce) == true
        }
      }
    }
    let installed = session.installPictureBinding { grant in
      if let grant { return self.attachForGrant(grant) }
      if let current = self.currentBinding() {
        return self.revoke(expected: current.grant, expectedNonce: current.nonce)
      }
      return true
    }
    guard installed else { return nil }
  }

  @MainActor
  func host(in view: AppShareMirrorView?) {
    guard let session else { return }
    surface.host(in: view, session: session)
  }

  func makeSink() -> MirrorLivePictureSink {
    MirrorLivePictureSink(
      grant: { [weak self] owner in
        guard let self, let grant = self.session?.pictureGrant(owner: owner),
          self.admission.shouldAdmit(traveling: Self.tag(grant))
        else { return nil }
        return grant
      },
      accept: { [weak self] picture in
        self?.ingest(picture)
      })
  }

  @MainActor
  @discardableResult
  func attachForGrant(_ grant: MirrorSession.PictureGrant) -> Bool {
    guard session?.pictureGrant(owner: grant.owner) == grant else { return false }
    let tag = Self.tag(grant)
    let previous = admission.current()
    guard let binding = admission.attach(tag: tag) else { return false }
    if previous == binding {
      surface.reevaluateReady()
      return true
    }
    if let previous { _ = decoder.invalidateAttachment(expected: previous.tag) }
    surface.attach(tag: tag, nonce: binding.nonce) { [weak self] ack in
      self?.ack(ack) ?? false
    }
    decoder.attachForShare(
      onDecodedPixel: { [weak self] pixel in
        self?.surface.renderOffer(pixel: pixel, tag: tag, nonce: binding.nonce)
      },
      onFirstFrame: nil,
      onPictureSizeChanged: nil,
      onNeedsKeyframe: gate.sender(for: binding),
      grantTag: tag)
    return true
  }

  @MainActor
  @discardableResult
  func revoke(expected: MirrorSession.PictureGrant, expectedNonce: UInt64) -> Bool {
    let tag = Self.tag(expected)
    guard admission.revoke(expectedTag: tag, expectedNonce: expectedNonce) else { return false }
    _ = decoder.invalidateAttachment(expected: tag)
    _ = surface.revoke(expectedTag: tag, expectedNonce: expectedNonce)
    return true
  }

  @MainActor
  func currentBinding() -> (grant: MirrorSession.PictureGrant, nonce: UInt64)? {
    admission.current().map { (Self.grant($0.tag), $0.nonce) }
  }

  @MainActor
  private func ingest(_ picture: MirrorLivePicture) {
    let traveling = Self.tag(picture.grant)
    guard session?.pictureGrant(owner: picture.grant.owner) == picture.grant,
      admission.shouldAdmit(traveling: traveling)
    else { return }
    let inbound = picture.inbound
    _ = decoder.submitPayload(
      inbound.payload, kind: inbound.kind, isKeyframe: inbound.isKeyframe, grantTag: traveling)
  }

  @MainActor
  private func ack(_ ack: MirrorRenderDriver.Ack) -> Bool {
    guard admission.isCurrent(tag: ack.grant, nonce: ack.nonce) else { return false }
    return session?.surfaceAccepted(Self.grant(ack.grant), sequence: ack.sequence, size: ack.size) ?? false
  }

  private static func tag(_ grant: MirrorSession.PictureGrant) -> MirrorPictureGrantTag {
    MirrorPictureGrantTag(owner: grant.owner, generation: grant.generation, scope: grant.scope)
  }

  private static func grant(_ tag: MirrorPictureGrantTag) -> MirrorSession.PictureGrant {
    MirrorSession.PictureGrant(owner: tag.owner, generation: tag.generation, scope: tag.scope)
  }
}

/// Opt-in only. The default store does not construct or wire this handoff.
enum MirrorLiveHandoff {
  struct Made {
    let decoder: MirrorHEVCDecoder
    let surface: MirrorPictureSurface
    let ingress: MirrorLivePictureIngress
    let sink: MirrorLivePictureSink
  }

  @MainActor
  static func make(session: MirrorSession) -> Made? {
    let decoder = MirrorHEVCDecoder()
    let surface = MirrorPictureSurface()
    guard let ingress = MirrorLivePictureIngress(decoder: decoder, surface: surface, session: session) else { return nil }
    return Made(decoder: decoder, surface: surface, ingress: ingress, sink: ingress.makeSink())
  }
}
