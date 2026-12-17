import Foundation

/// The Mirror microphone's local approval. One answer decides the publication's microphone
/// authority and the state the receiver shows, so a refusal leaves neither an approval nor a
/// stale request behind. The phone session's trust gate is phoneMicrophoneArm's; this only
/// records its answer.
enum MirrorMicrophoneApproval {
    /// Writes one arm's answer to the publication and returns the approved request, or nil when
    /// the microphone is not granted (a refusal, or a capture that is no longer this grant's).
    @discardableResult
    static func apply(armed: Bool, request: String, to publication: ScopedPublication,
                      generation: UUID, epoch: UUID) -> String? {
        let granted: String? = armed ? request : nil
        guard publication.setMirrorAudio(mic: true, request: granted,
                                         generation: generation, epoch: epoch) else { return nil }
        return granted
    }

    /// A route that could not arm withdraws the approval it was given, so the grant admits no
    /// microphone packets afterwards.
    static func withdraw(from publication: ScopedPublication, generation: UUID, epoch: UUID) {
        publication.setMirrorAudio(mic: true, request: nil, generation: generation, epoch: epoch)
    }
}
