import Foundation

/// Testable core of the live picture ingress (W3 R2). Pure Foundation: no
/// UIKit, session, transport or decoder imports, so the macOS offline
/// harness exercises the real admission logic.
///
/// The traveling grant is captured once at wire-header admission and carried
/// with every frame through payload reads. This core never rereads a newer
/// grant: admission, decode submission and acceptance all use the traveling
/// grant. A regrant or revoke that lands after admission cannot redirect
/// the in-flight frame.
final class MirrorIngressAdmission {
  private let lock = NSLock()
  private var attached: MirrorPictureGrantTag?

  func attach(tag: MirrorPictureGrantTag) {
    lock.withLock { attached = tag }
  }

  func current() -> MirrorPictureGrantTag? {
    lock.withLock { attached }
  }

  /// Exact traveling-grant check, serialized with attach/revoke: a frame is
  /// admitted only while its header-captured grant still equals the
  /// attached grant. A body arriving after a replacement (A after B) is
  /// dropped here and never enters the replacement.
  func shouldAdmit(traveling: MirrorPictureGrantTag) -> Bool {
    lock.withLock { attached == traveling }
  }

  /// Conditional revoke: a stale detach/cleanup carrying an old grant can
  /// never clear the replacement. Returns true only when it cleared.
  @discardableResult
  func revoke(expected: MirrorPictureGrantTag) -> Bool {
    lock.withLock {
      guard attached == expected else { return false }
      attached = nil
      return true
    }
  }
}

/// The kind-44 hook bound to the originating whole grant (W3 R2).
///
/// The sender installed into the decoder at attach captures the grant tag.
/// On fire it revalidates attached == captured before invoking the
/// downstream sender, so a keyframe ask from a retired chain can never emit
/// on behalf of the replacement. The downstream itself is set by the
/// handoff owner (future owned-link kind-44 write, authorized again at
/// irreversible write admission); it sends nothing else, and nothing today.
/// Throttling and currency stay in the decoder's coalesced ask gate; this
/// gate adds grant binding and handoff safety with no socket changes.
final class MirrorKeyframeGate {
  private let lock = NSLock()
  private weak var admission: MirrorIngressAdmission?
  private var downstream: (() -> Void)?

  init(admission: MirrorIngressAdmission, downstream: (() -> Void)? = nil) {
    self.admission = admission
    self.downstream = downstream
  }

  func setDownstream(_ sender: (() -> Void)?) {
    lock.withLock { downstream = sender }
  }

  func sender(for tag: MirrorPictureGrantTag) -> (() -> Void) {
    { [weak self] in
      guard let self else { return }
      let bound: (() -> Void)? = self.lock.withLock {
        guard self.admission?.current() == tag else { return nil }
        return self.downstream
      }
      bound?()
    }
  }
}
