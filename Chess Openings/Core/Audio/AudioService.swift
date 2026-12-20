import Foundation
import AVFoundation

/// Plays short sound effects. The protocol keeps call sites decoupled
/// from `AVAudioPlayer` so views can be tested against a fake.
protocol AudioServicing: AnyObject {
    func play(_ effect: SoundEffect)
}

/// Default `AudioServicing` implementation backed by `AVAudioPlayer`.
///
/// One player per effect is lazily created and cached so repeat plays
/// don't re-decode the mp3. The shared session is set to `.ambient`
/// so the app mixes politely with music and background audio.
///
/// `isEnabled` is injected as a closure so callers can wire it to any
/// reactive storage (e.g. a SwiftData `UserSettings.soundsEnabled`).
///
/// The class is `@MainActor` to match the default actor isolation used
/// by the rest of the app — it's called from SwiftUI views.
@MainActor
final class AudioService: AudioServicing {
    private let isEnabled: () -> Bool
    private var players: [SoundEffect: AVAudioPlayer] = [:]
    private var sessionConfigured = false

    /// Last effect the service attempted to play while un-muted.
    /// Exposed primarily for tests.
    private(set) var lastAttemptedEffect: SoundEffect? = nil

    /// A move sound staged by `arm(_:)`, waiting for the board's move
    /// animation to finish before it plays (see `flushArmed`).
    private var armedEffect: SoundEffect? = nil
    // AVAudioPlayer holds its delegate weakly. Only the final move needs one.
    private var pendingVictory: MoveSoundCompletion?

    init(isEnabled: @escaping () -> Bool) {
        self.isEnabled = isEnabled
        // Session config is deferred to first real play() call. Touching
        // `AVAudioSession` inside the xctest host on the simulator has
        // been observed to abort the process at teardown, so we only
        // configure the session when we're actually about to make noise.
    }

    /// Keep deinit nonisolated so the runtime doesn't hop to MainActor
    /// for teardown. There's a long-standing simulator bug that aborts
    /// the test host when a `@MainActor` class is dealloc'd via the
    /// actor-isolated deinit path.
    nonisolated deinit { }

    func play(_ effect: SoundEffect) {
        _ = start(effect)
    }

    private func start(_ effect: SoundEffect, delegate: AVAudioPlayerDelegate? = nil) -> Bool {
        guard isEnabled() else {
            lastAttemptedEffect = nil
            return false
        }
        lastAttemptedEffect = effect
        guard let player = loadPlayer(for: effect) else { return false }
        configureSessionIfNeeded()
        player.delegate = delegate
        player.currentTime = 0
        return player.play()
    }

    /// The drill grades the line immediately. Its celebration waits for the
    /// board to land the piece and for the final move's clip to finish.
    func bindDrill(_ session: DrillSession, onVictory: @escaping () -> Void) {
        session.onMoveApplied = { [weak self] move, pre, post, byUser in
            self?.arm(.forMove(move, pre: pre, post: post, byUser: byUser))
        }
        session.onLineComplete = { [weak self, weak session] in
            guard let self, session?.isScoredCompletion == true else { return }
            self.pendingVictory = MoveSoundCompletion { [weak self, weak session] in
                guard let self else { return }
                self.pendingVictory = nil
                guard session?.isScoredCompletion == true else { return }
                self.play(.lineVictory)
                onVictory()
            }
        }
        session.onIncorrectMove = { [weak self] _, _ in self?.play(.wrongMove) }
    }

    func cancelPendingMove() {
        armedEffect = nil
        pendingVictory = nil
    }

    /// Both playout screens flush this cue when the piece lands.
    /// The session sets its game-over status after the move callback.
    func bindPlayout(_ session: EnginePlayoutSession) {
        session.onMoveApplied = { [weak self] move, pre, post, byUser in
            let effect = move.checkState == .checkmate
                ? SoundEffect.gameEnd
                : .forMove(move, pre: pre, post: post, byUser: byUser)
            self?.arm(effect)
        }
    }

    /// Stage a move sound without playing it. The board's piece-move
    /// animation runs ~90ms after the move is applied to the model;
    /// arming here and flushing from the animation-completion callback
    /// lands the sound exactly as the piece reaches its square instead
    /// of before it has finished sliding. Only one move sound is ever
    /// in flight (moves are >700ms apart), so a single slot suffices.
    func arm(_ effect: SoundEffect) {
        pendingVictory = nil
        armedEffect = effect
    }

    /// Play and clear the armed move sound, if any. Driven by the
    /// board's move-animation completion. A no-op when nothing is
    /// armed, so position changes that aren't moves (undo, reset,
    /// restore) stay silent.
    func flushArmed() {
        guard let effect = armedEffect else { return }
        armedEffect = nil
        if !start(effect, delegate: pendingVictory) {
            // Muted or unavailable audio has nothing left to wait for.
            pendingVictory?.finish()
        }
    }

    private func configureSessionIfNeeded() {
        guard !sessionConfigured else { return }
        sessionConfigured = true
        // `.ambient` already implies mixable, but specifying
        // `.mixWithOthers` explicitly is belt-and-braces — and we
        // deliberately DO NOT call `setActive(true)`. Activating the
        // session, even on `.ambient`, can interrupt other audio
        // (e.g. a podcast or music app) on some iOS versions. Leaving
        // it inactive lets AVAudioPlayer just decode + emit through
        // the existing mixing chain.
        try? AVAudioSession.sharedInstance().setCategory(
            .ambient,
            mode: .default,
            options: [.mixWithOthers]
        )
    }

    private func loadPlayer(for effect: SoundEffect) -> AVAudioPlayer? {
        if let existing = players[effect] { return existing }
        guard let url = Bundle.main.url(forResource: effect.fileName, withExtension: "mp3") else {
            assertionFailure("missing sound: \(effect.fileName).mp3")
            return nil
        }
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.prepareToPlay()
        players[effect] = player
        return player
    }
}

/// Releasing this delegate cancels the celebration if the player leaves or
/// a different move replaces the pending one.
@MainActor
private final class MoveSoundCompletion: NSObject, AVAudioPlayerDelegate {
    let finish: () -> Void

    init(_ finish: @escaping () -> Void) {
        self.finish = finish
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.finish() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in self?.finish() }
    }
}
