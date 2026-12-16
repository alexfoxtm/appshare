import Foundation

/// When a prompt window may close by itself. Never while VoiceOver is on (it may be reading the
/// window), while the window has the keyboard (someone is using it), or while the pointer is over
/// it; otherwise it closes as it always has, after its own delay.
enum PromptAutoClose {
    /// Whether the window may close now, given what holds it.
    static func mayClose(voiceOver: Bool, keyWindow: Bool, pointerInside: Bool) -> Bool {
        !voiceOver && !keyWindow && !pointerInside
    }

    /// Waits out `delay`, then waits until `mayClose` holds, in `step` slices. Returns when it may
    /// close, or when the task is cancelled (the view went away or its state changed).
    @MainActor
    static func wait(delay: Duration, step: Duration = .milliseconds(100),
                     mayClose: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let start = clock.now
        while clock.now - start < delay {
            try? await Task.sleep(for: step)
            if Task.isCancelled { return }
        }
        while !mayClose() {
            try? await Task.sleep(for: step)
            if Task.isCancelled { return }
        }
    }
}
