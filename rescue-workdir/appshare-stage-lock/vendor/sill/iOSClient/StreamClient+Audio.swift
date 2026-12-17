import Foundation
import Network
import QuartzCore
import StreamProtocol
import UIKit

// MARK: - The Mac's sound (docs/audio-plan.md §7.5)

extension StreamClient {
    /// Where this device's mute is kept: local, per device, remembered across launches.
    static let soundMutedKey = "Sill.soundMuted"

    var canPlayScopedAudio: Bool {
        AudioOutput.supportsScopedAudio && connected && hostScopedWindow && lockWhy == nil
            && !switchingWindow && scopedAudioGrant != nil
    }

    var canUseScopedVoiceChat: Bool {
        canPlayScopedAudio && scopedMicrophoneGrant != nil && MicrophonePolicy.macTakes(microphoneInputs)
    }

    func setScopedAudioPlaying(_ on: Bool) {
        guard let grant = scopedAudioGrant, !on || canPlayScopedAudio else { return }
        noteAction()
        if !on {
            if scopedMicrophoneRequest?.audioGrant != nil { scopedMicrophoneRequest = nil }
            if scopedVoiceChatOn { stopScopedMicrophone() }
        }
        scopedAudioPlaying = on
        sound.setScopedConsent(grant, on: on)
    }

    func setScopedVoiceChat(_ on: Bool) {
        if !on {
            revokeScopedVoice()
            return
        }
        guard canUseScopedVoiceChat, let audioGrant = scopedAudioGrant else { return }
        requestScopedMicrophone(for: audioGrant)
    }

    func revokeScopedVoice() {
        stopScopedMicrophone()
        if scopedAudioPlaying, let grant = scopedAudioGrant {
            scopedAudioPlaying = false
            sound.setScopedConsent(grant, on: false)
        }
    }

    func beginSoundSession(on connection: NWConnection, away: Bool) {
        scopedAudioGrantChanged(nil)
        scopedMicrophoneGrantChanged(nil)
        sound.sessionStarted(owner: ObjectIdentifier(connection), away: away, sendListen: soundSender(for: connection))
    }

    func soundSender(for connection: NWConnection) -> (ScopedAudioListen) -> Bool {
        let link = sessionLink
        return { [weak connection, weak link] listen in
            guard let connection, let link else { return false }
            let message = StreamMessage(kind: .scopedAudioListen, timestamp: Date().timeIntervalSince1970,
                                        isKeyframe: false, payload: Wire.encode(listen))
            return link.sendOnCurrent(message.serialized(), connection: connection)
        }
    }

    static func scopedSoundGrant(in list: WindowList) -> String? {
        guard AudioOutput.supportsScopedAudio, list.scopedWindow == true, list.locked != true,
              let token = list.scopedAudio, UUID(uuidString: token)?.uuidString.lowercased() == token else { return nil }
        switch list.active {
        case .desktop where ViewerModeState.mirrorPictureScope(in: list, paired: true) != nil: return token
        case .window(let id) where list.windows.contains(where: { $0.id == id }): return token
        default: return nil
        }
    }

    func scopedAudioGrantChanged(_ grant: String?) {
        guard grant != scopedAudioGrant else { return }
        if scopedVoiceChatOn { revokeScopedVoice() }
        if scopedMicrophoneRequest?.audioGrant != nil { scopedMicrophoneRequest = nil }
        scopedAudioPlaying = false
        scopedAudioGrant = grant
    }

    /// The Mac has sound: its settings on this connection carry Send Audio, on or off (Sill for Mac with
    /// sound, and SillHost), so the Settings panel's Mute switch shows (Noah, 2026-10-27: Send Audio and
    /// Mute as the panel's switches). Nil from a Mac without sound, and no settings yet, read as no.
    /// Across a move's hand-over, what the last connection said until the new one says
    /// (`soundAcrossMove`), so the switch never blinks out.
    var macHasSound: Bool {
        if let shown = settings.displayed { return shown.sendAudio != nil }
        return soundAcrossMove ?? false
    }

    /// The Settings panel's Mute (This iPad's group), and headphones taken out: mute or unmute this
    /// device alone, at once, without asking the Mac (it keeps sending), and remember it. Main thread.
    func setSoundMuted(_ on: Bool) {
        noteAction()
        guard soundMuted != on else { return }
        soundMuted = on
        UserDefaults.standard.set(on, forKey: Self.soundMutedKey)
        #if DEBUG
        print("audio: Mute \(on ? "on: mutes" : "off: unmutes") this device")
        #endif
    }

    /// Headphones taken out while the sound played (AudioOutput): muted, as a video app pauses, and
    /// said. Main thread.
    func headphonesOut() {
        guard !soundMuted else { return }
        setSoundMuted(true)
        UIAccessibility.post(notification: .announcement, argument: "Sound muted: headphones disconnected.")
    }

    /// A kind 43 on the session's connection, handed to the sound's queue as it came, and to a recording's own
    /// decoder (StreamRecorder: Mute, the background and a call change nothing of what it records). On `queue`.
    func receiveAudio(_ header: StreamHeader, _ data: Data, from connection: NWConnection) {
        guard let message = AudioMessage.parse(data) else { return }
        let owner = ObjectIdentifier(connection)
        switch message {
        case .format(let f): lastAudioFormat = f; sound.format(f, owner: owner)
        case .packets(let p): sound.packets(p, stamp: header.timestamp, owner: owner)
        }
        recordingTap?.audio(message, stamp: header.timestamp)
    }

    /// For the sound's guard (rule 3): each frame's stamp, taken as it came, on the monotonic clock the
    /// sound's packets are taken on; until the session's first format the output only keeps the last
    /// few, so a session without sound hands its queue nothing. On `queue`.
    func frameForSound(_ header: StreamHeader) {
        sound.frame(stamp: header.timestamp, arrival: CACurrentMediaTime())
    }

    #if DEBUG
    /// `-SillSoundToggle <s>[,<s>…]`: at each of these seconds after the stream screen shows, the panel's
    /// Mute switch is flipped as a tap would flip it (the harness cannot tap); `-SillSoundSwitchAt <s>`
    /// turns it on, then off a second later. Once per launch.
    func runSoundArguments() {
        guard !Self.soundArgumentsRan else { return }
        Self.soundArgumentsRan = true
        let defaults = UserDefaults.standard
        let times = (defaults.string(forKey: "SillSoundToggle") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 >= 0 }
        for t in times {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                guard let self else { return }
                print("audio: harness: Mute flipped at \(t) s")
                self.setSoundMuted(!self.soundMuted)
            }
        }
        let at = defaults.double(forKey: "SillSoundSwitchAt")
        if at > 0 {
            for (dt, mute) in [(0.0, true), (1.0, false)] {
                DispatchQueue.main.asyncAfter(deadline: .now() + at + dt) { [weak self] in
                    print("audio: harness: Mute turned \(mute ? "on" : "off")")
                    self?.setSoundMuted(mute)
                }
            }
        }
    }
    private static var soundArgumentsRan = false
    #endif
}
