import AVFoundation
import AnglesiteCore

/// Plays (or doesn't) the synthesized dial-up modem sound effect
/// (`DialupModemSoundEffect`) while a "loading" operation is in flight — dev-server startup,
/// or a publish the owner asked for. `play()` checks `AppSettings.shared.playsDialupSoundEffect`
/// first and never touches the audio engine when the setting is off.
@MainActor
protocol DialupSoundEffectPlaying {
    /// Starts one modem call if the setting is on and no call is in progress. The call plays once
    /// and then the modem is silent, however long the operation takes. No-op when the setting is
    /// off. Idempotent until `stop()`, so a call that ended does not dial again.
    func play()
    /// Stops playback, also in the middle of the call. Idempotent while already stopped.
    func stop()
}

extension DialupSoundEffectPlaying {
    /// Plays for the publish that `deploy` has just started, unless it is an automatic one: that
    /// follows every saved edit, so the modem would dial while the owner writes.
    func play(forPublishOf deploy: DeployModel) {
        guard !deploy.isAutomaticPublish else { return }
        play()
    }
}

/// Thin `AVFoundation` glue by design — deliberately untested directly (mirrors
/// `CompletionNotifier`'s shape). The audio it plays (`DialupModemSoundEffect`) is unit-tested
/// in `AnglesiteCoreTests`.
@MainActor
final class DialupSoundEffectPlayer: DialupSoundEffectPlaying {
    /// The AVFoundation objects that are expensive to build (synthesized PCM buffer, audio
    /// engine, player node) — bundled together so they can be constructed lazily on first real
    /// playback instead of unconditionally in `init`. Building `AVAudioEngine` and touching
    /// `engine.mainMixerNode` forces CoreAudio HAL unit instantiation on first use, so this must
    /// stay off the `init` path: two independent players are constructed per site window
    /// regardless of whether the setting is on.
    private struct PreparedAudio {
        let engine: AVAudioEngine
        let playerNode: AVAudioPlayerNode
        let buffer: AVAudioPCMBuffer
    }

    /// The samples of the call, computed one time for all players and off the main actor: they take
    /// long enough to hold up the progress view that appears at the same moment. A `static let` is
    /// lazy, so nothing runs while the setting stays off.
    private static let samples = Task.detached(priority: .userInitiated) {
        DialupModemSoundEffect.samples()
    }

    private let settings: AppSettings
    private var prepared: PreparedAudio?
    /// True from `play()` until `stop()`, also after the call has ended. This is what stops a
    /// finished call from dialing again during the same operation.
    private var isActive = false
    /// Identifies the newest `play()`. The samples and the end of the playback both arrive later,
    /// and either can belong to a call that was stopped in the meantime.
    private var currentCall = 0

    init(settings: AppSettings = .shared) {
        self.settings = settings
    }

    /// Builds the engine/buffer/node graph, unless that already happened. Only reached from
    /// `play()`, after the settings-and-idempotency guard passes —
    /// so this cost is paid at most once per player, and never at all while the setting stays
    /// off.
    private func prepare(_ samples: [Float]) -> PreparedAudio {
        if let prepared { return prepared }
        // Mono, at the 8 kHz of `DialupModemSoundEffect.sampleRate`; the main mixer converts it to
        // the rate of the output device. Always valid, so the failable initializers below can't
        // realistically return nil for these fixed, known-good inputs.
        let format = AVAudioFormat(
            standardFormatWithSampleRate: DialupModemSoundEffect.sampleRate, channels: 1)!
        let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        pcmBuffer.frameLength = AVAudioFrameCount(samples.count)
        let channelData = pcmBuffer.floatChannelData![0]
        for (index, sample) in samples.enumerated() {
            channelData[index] = sample
        }
        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        engine.attach(playerNode)
        // Freshly attached nodes with this fixed, known-good format can't realistically fail to
        // connect, so a thrown error here (macOS 27's throwing `connectNode` replaces the
        // deprecated non-throwing `connect`) is discarded like the force-unwraps above.
        try? engine.connectNode(playerNode, to: engine.mainMixerNode, format: format)
        let result = PreparedAudio(engine: engine, playerNode: playerNode, buffer: pcmBuffer)
        prepared = result
        return result
    }

    func play() {
        guard settings.playsDialupSoundEffect, !isActive else { return }
        isActive = true
        currentCall += 1
        let call = currentCall
        Task { [weak self] in
            let samples = await Self.samples.value
            self?.start(call, samples: samples)
        }
    }

    /// Plays `samples`, unless `call` was stopped while they were computed.
    private func start(_ call: Int, samples: [Float]) {
        guard isActive, call == currentCall else { return }
        let prepared = prepare(samples)
        do {
            try prepared.engine.start()
        } catch {
            // Purely decorative — a failure to start the audio engine (e.g. no output device)
            // should never surface to the user or block the operation it's soundtracking.
            isActive = false
            return
        }
        // One time, not `.loops`: a real modem turns its speaker off when it connects. The handler
        // runs on an audio thread, so it must not inherit the main actor from this method.
        prepared.playerNode.scheduleBuffer(
            prepared.buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack
        ) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.finish(call) }
        }
        do {
            // macOS 27's throwing `playAudio` replaces the deprecated non-throwing `play`.
            try prepared.playerNode.playAudio()
        } catch {
            // Same rationale as the `engine.start()` failure above: never surface or block.
            isActive = false
            halt()
        }
    }

    /// Releases the output device when `call` has ended by itself. The handler above also fires for
    /// a call that was stopped, and by then a newer one may be playing.
    private func finish(_ call: Int) {
        guard isActive, call == currentCall else { return }
        halt()
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        halt()
    }

    /// Does nothing when the audio was never prepared, as when `stop()` arrives before the samples.
    private func halt() {
        prepared?.playerNode.stop()
        prepared?.engine.stop()
    }
}
