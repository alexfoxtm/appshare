import Foundation

/// Testable core of the live picture ingress (W3). Pure Foundation: no
/// UIKit, session, transport or decoder imports, so the macOS offline
/// harness exercises the real admission logic.
///
/// The traveling grant is captured once at wire-header admission and carried
/// with every frame through payload reads. This core never rereads a newer
/// grant: admission, decode submission and acceptance all use the traveling
/// grant. A regrant or revoke that lands after admission cannot redirect
/// the in-flight frame.
///
/// One attachment identity: every attach of a new grant mints a fresh nonce.
/// Media, cleanup and ACKs carry (tag, nonce); anything with a stale nonce
/// is rejected — including across a same-grant rehost, which mints a fresh
/// nonce for the same tag. Duplicate attach of the currently attached grant
/// is idempotent and keeps the existing nonce.
final class MirrorIngressAdmission {
  struct Binding: Equatable {
    let tag: MirrorPictureGrantTag
    let nonce: UInt64
  }

  private let lock = NSLock()
  private var bound: Binding?
  private var nextNonce: UInt64 = 0

  /// Attach a grant. Idempotent: re-attaching the current tag returns the
  /// existing binding (same nonce, nothing reset).
  func attach(tag: MirrorPictureGrantTag) -> Binding {
    lock.withLock {
      if let bound, bound.tag == tag { return bound }
      nextNonce &+= 1
      let binding = Binding(tag: tag, nonce: nextNonce)
      bound = binding
      return binding
    }
  }

  func current() -> Binding? {
    lock.withLock { bound }
  }

  /// Exact attachment check for media, cleanup and ACK paths.
  func isCurrent(tag: MirrorPictureGrantTag, nonce: UInt64) -> Bool {
    lock.withLock { bound == Binding(tag: tag, nonce: nonce) }
  }

  func isCurrent(_ binding: Binding) -> Bool {
    lock.withLock { bound == binding }
  }

  /// Exact traveling-grant check, serialized with attach/revoke: a frame is
  /// admitted only while its header-captured grant still equals the
  /// attached grant. A body arriving after a replacement (A after B) is
  /// dropped here and never enters the replacement. Tag-only by design:
  /// the decoder rechecks the tag atomically at admission, and the nonce
  /// gates the media offer, cleanup and ACK paths downstream.
  func shouldAdmit(traveling: MirrorPictureGrantTag) -> Bool {
    lock.withLock { bound?.tag == traveling }
  }

  /// Conditional revoke: only clears when the expected (tag, nonce) pair
  /// is still the current attachment. A stale detach — old grant or old
  /// nonce — returns false and changes nothing, so it can never clear a
  /// replacement or a same-grant rehost.
  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    lock.withLock {
      guard bound == Binding(tag: expectedTag, nonce: expectedNonce) else { return false }
      bound = nil
      return true
    }
  }
}

/// The kind-44 hook bound to the originating whole attachment (W3 R3).
///
/// The sender installed into the decoder captures the full binding. On fire
/// it revalidates the binding against the admission, then passes the
/// originating identity — tag and nonce — to the downstream writer. The
/// downstream is the future immutable link writer, which checks the
/// identity again at serialized write admission; a replacement link never
/// receives a retired ask. The downstream sends nothing else, and nothing
/// today (no socket changes): the default is absent. The decoder's own
/// coalesced ask gate (generation + chain currency) runs first; this gate
/// adds attachment binding and handoff safety.
final class MirrorKeyframeGate {
  private let lock = NSLock()
  private weak var admission: MirrorIngressAdmission?
  private var downstream: ((MirrorPictureGrantTag, UInt64) -> Void)?

  init(admission: MirrorIngressAdmission, downstream: ((MirrorPictureGrantTag, UInt64) -> Void)? = nil) {
    self.admission = admission
    self.downstream = downstream
  }

  func setDownstream(_ sender: ((MirrorPictureGrantTag, UInt64) -> Void)?) {
    lock.withLock { downstream = sender }
  }

  /// Parameterless sender for the decoder, bound to the originating
  /// binding. Fires downstream only while that exact attachment is still
  /// current; the originating identity travels with the send.
  func sender(for binding: MirrorIngressAdmission.Binding) -> (() -> Void) {
    { [weak self] in
      guard let self else { return }
      let fire: ((MirrorPictureGrantTag, UInt64) -> Void)? = self.lock.withLock {
        guard self.admission?.isCurrent(binding) == true else { return nil }
        return self.downstream
      }
      fire?(binding.tag, binding.nonce)
    }
  }
}
