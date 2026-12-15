import Foundation

/// One immutable attachment per session grant. The nonce additionally fences
/// local callbacks. Moving the surface between views preserves both identities.
final class MirrorIngressAdmission {
  struct Binding: Equatable {
    let tag: MirrorPictureGrantTag
    let nonce: UInt64
  }

  private let lock = NSLock()
  private var bound: Binding?
  private var nextNonce: UInt64 = 0
  // An ingress serves one session. Share generations increase for that
  // session's lifetime, even across reconnects; an owner can never go back.
  private var highest: MirrorPictureGrantTag?

  /// Attach a grant. Idempotent: re-attaching the current tag returns the
  /// existing binding (same nonce, nothing reset).
  func attach(tag: MirrorPictureGrantTag) -> Binding? {
    lock.withLock {
      if let bound, bound.tag == tag { return bound }
      if let highest {
        guard tag.owner >= highest.owner, tag.generation > highest.generation else { return nil }
      }
      highest = tag
      nextNonce += 1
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
  /// replacement. A host move leaves the binding untouched.
  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    lock.withLock {
      guard bound == Binding(tag: expectedTag, nonce: expectedNonce) else { return false }
      bound = nil
      return true
    }
  }
}

/// The decoder's recovery hook forwards the originating binding to the session
/// writer, which checks it again when the owned link admits the write.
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
