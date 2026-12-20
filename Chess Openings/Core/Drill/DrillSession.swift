import Foundation
import ChessKit
import Observation

struct LineSnapshot: Sendable {
    let plies: [BookPly]
}

@Observable
@MainActor
final class DrillSession {
    let line: LineSnapshot
    let oracle: MoveOracle
    var mode: DrillMode
    let masteryThreshold: Int

    /// Delay in milliseconds inserted between the user's move and the
    /// session's scripted reply, so the board animation from the user
    /// move can resolve before the reply begins. Defaults to 0 so tests
    /// stay fast; the UI sets a human-friendly delay.
    var scriptedReplyDelayMs: Int = 0

    /// Fires after every move applied to the board — user moves,
    /// scripted replies, and black-side autoplay openings. Consumers
    /// (e.g. the audio layer) get the move plus pre/post positions and
    /// a `byUser` flag so they can classify the event in context.
    var onMoveApplied: ((Move, Position, Position, Bool) -> Void)?

    /// Fires the instant `status` transitions to `.lineComplete`.
    /// Consumers use this to trigger one-shot end-of-line effects
    /// (victory sound, celebration animation) that shouldn't be
    /// re-fired by later observable updates.
    var onLineComplete: (() -> Void)?

    /// Fires when the user submits a move that isn't in the book.
    /// Independent of the resulting `DrillStatus` — both strict and
    /// show-and-retry modes fire this. The `bookPly` is what the
    /// session expected at this position; `playedSan` is the SAN of
    /// the move the user actually played.
    var onIncorrectMove: ((_ bookPly: BookPly, _ playedSan: String) -> Void)?

    private(set) var position: Position
    private(set) var history: [Move]
    private(set) var preMovePositions: [Position]
    /// Parallel to `history`: `true` for moves the user submitted, `false`
    /// for scripted replies, black-side autoplay, and "show line" preview
    /// plies. Used to detect the black-side autoplay scaffold state so
    /// `undo` doesn't pop past it.
    private(set) var historyByUser: [Bool]
    private(set) var status: DrillStatus
    private(set) var correctStreak: Int
    private(set) var completedWithoutMistake: Bool

    /// A takeback, preview or mid-line start makes this run practice until reset.
    /// Mistakes are separate: a full attempt with a mistake still resets the streak.
    private var isPractice = false

    // Invalidate suspended submissions on undo/reset, even if the player
    // immediately replays the same move before the old reply wakes up.
    @ObservationIgnored private var revision = 0

    var isScoredCompletion: Bool {
        status == .lineComplete && !isPractice && historyByUser.contains(true)
    }

    /// Total seconds the user has been actively on the clock for this
    /// line — summed over every wall-clock interval where the board was
    /// waiting on the user (status `.waitingForUser` or `.mistake`).
    /// Scripted reply delays and black-side autoplay time are excluded.
    private(set) var userThinkingTime: TimeInterval = 0

    /// Wall-clock instant the current "it's your turn" interval began,
    /// or `nil` while the session is mid-computer-action (scripted
    /// reply in flight, line complete). The next `submit(_:)` accumulates
    /// `now - lastPromptAt` into `userThinkingTime` before clearing it.
    private var lastPromptAt: Date?

    /// Average seconds-per-ply for the just-completed line, or `nil`
    /// if the line isn't complete. Uses `userThinkingTime` (computer
    /// time excluded) divided by total plies in the line, so black-side
    /// drills are judged on the same scale as white-side drills.
    var averageSecondsPerPly: Double? {
        guard case .lineComplete = status, !line.plies.isEmpty else { return nil }
        return userThinkingTime / Double(line.plies.count)
    }

    /// Position immediately before the most recent applied move, or `nil`
    /// if no move has been applied yet. Exposed so downstream consumers
    /// (e.g. the audio layer) can classify the last move in context.
    var lastPreMovePosition: Position? { preMovePositions.last }

    /// The most recent move applied to the board (either the user's
    /// move or the scripted reply, whichever was last), or `nil` if
    /// no move has been played yet.
    var lastAppliedMove: Move? { history.last }

    /// chesskit's `Board` is the stateful wrapper that knows how to
    /// apply a move and update `position`. we keep one here and
    /// mirror its `position` on `self` after each mutation.
    private var board: Board

    /// Which colour the user is drilling. Locks every `undo()` down to
    /// a state where `position.sideToMove == userSide`, so the user
    /// can NEVER be left on the opponent's clock — that misalignment
    /// is the side-swap bug (see CLAUDE.md).
    let userSide: Side

    /// True when the current `.lineComplete` state was reached via a
    /// show-line autoplay step (the playback feature) rather than the
    /// user finishing the line themselves. The "perfect" / "speedy"
    /// banners suppress when this is set — it would be misleading to
    /// celebrate a line the user just watched play out.
    /// Reset by `reset()`; cleared on every non-show-line autoplay
    /// completion so a manual run-through afterwards earns its medals.
    private(set) var completedViaShowLine: Bool = false

    init(
        line: LineSnapshot,
        oracle: MoveOracle,
        mode: DrillMode,
        masteryThreshold: Int,
        initialStreak: Int = 0,
        userSide: Side = .white
    ) {
        self.line = line
        self.oracle = oracle
        self.mode = mode
        self.masteryThreshold = masteryThreshold
        self.userSide = userSide
        self.board = Board(position: .standard)
        self.position = .standard
        self.history = []
        self.preMovePositions = []
        self.historyByUser = []
        self.status = .waitingForUser
        self.correctStreak = initialStreak
        self.completedWithoutMistake = true
        // user is on the clock the moment the session shows the board.
        // for black-side drills, autoplayNextBookPly re-stamps (discarding
        // this pre-autoplay interval) so only real user time accumulates.
        self.lastPromptAt = Date()
    }

    func submit(_ move: Move) async {
        guard status != .evaluating, status != .lineComplete else { return }
        let submittedRevision = revision

        // close the current "your turn" interval — the user just acted.
        // clear the stamp so the scripted-reply sleep below isn't counted.
        accumulateUserThinking()

        // allow recovery from a prior mistake (show-and-retry)
        if case .mistake = status { status = .waitingForUser }
        status = .evaluating

        let candidates = await oracle.acceptableMoves(at: position, history: history)
        guard submittedRevision == revision else { return }
        guard let match = candidates.first(where: { Self.sameChessMove($0.move, move) }) else {
            // off-book
            completedWithoutMistake = false
            if !isPractice { correctStreak = 0 }
            let bookPly = history.count < line.plies.count
                ? line.plies[history.count]
                : BookPly(san: "", uci: "")
            let playedSan = SanCodec.format(move, in: position)
            onIncorrectMove?(bookPly, playedSan)
            switch mode {
            case .strict:
                // ui snaps piece back; no state change
                status = .waitingForUser
            case .showAndRetry:
                if let first = candidates.first {
                    status = .mistake(book: first, played: move)
                } else {
                    status = .waitingForUser
                }
            }
            // user stays on the clock for the retry
            lastPromptAt = Date()
            return
        }

        // match — apply user move via Board
        recordApply(match.move, byUser: true)

        // apply scripted reply if there is one, after a brief pause so
        // the user's piece animation can finish before the reply starts
        if history.count < line.plies.count {
            let replyPly = line.plies[history.count]
            if let replyMove = SANParser.parse(move: replyPly.san, in: position) {
                if scriptedReplyDelayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(scriptedReplyDelayMs))
                    guard submittedRevision == revision else { return }
                }
                recordApply(replyMove, byUser: false)
            }
        }

        if history.count >= line.plies.count {
            completedViaShowLine = false
            finishLine()
        } else {
            status = .waitingForUser
            lastPromptAt = Date()
        }
    }

    /// Add the elapsed time since `lastPromptAt` to `userThinkingTime`
    /// and clear the stamp. No-op if the stamp isn't set (e.g. the
    /// session is mid-scripted-action). Call before the "it's your turn"
    /// interval closes.
    private func accumulateUserThinking() {
        guard let stamp = lastPromptAt else { return }
        userThinkingTime += Date().timeIntervalSince(stamp)
        lastPromptAt = nil
    }

    private func apply(_ move: Move, byUser: Bool) {
        let pre = position
        // chesskit's promotion mechanic is two-step: `move(pieceAt:to:)`
        // half-applies a promotion (pawn on final rank, side-to-move
        // toggled) and parks `board.state` at `.promotion(_)`.
        // `completePromotion` commits the user's piece choice. If we
        // skip this here, the board jams and any caller that consults
        // `board.state` for termination/promotion will read an
        // inconsistent state.
        let pending = board.move(pieceAt: move.start, to: move.end)
        var committed = pending ?? move
        if case .promotion = board.state,
           let pending,
           let promo = move.promotedPiece {
            committed = board.completePromotion(of: pending, to: promo.kind)
        }
        position = board.position
        // Forward the chesskit-processed move so capture/castle/check
        // metadata is populated even when the incoming `move` came from
        // a path that didn't fill it (e.g. SAN strings without `+`/`#`).
        onMoveApplied?(committed, pre, position, byUser)
    }

    /// Silently replay a persisted history of `(move, byUser)` pairs from
    /// the standard starting position. Used to restore a mid-drill session
    /// after a relaunch. Suppresses `onMoveApplied` / `onLineComplete` so
    /// audio sfx and confetti don't fire for moves the user already saw.
    /// If the replayed history fills the line, the session ends in
    /// `.lineComplete`; otherwise the user is back on the clock.
    func restore(history persisted: [(move: Move, byUser: Bool)]) {
        let priorMoveApplied = onMoveApplied
        let priorLineComplete = onLineComplete
        let priorIncorrect = onIncorrectMove
        onMoveApplied = nil
        onLineComplete = nil
        onIncorrectMove = nil
        defer {
            onMoveApplied = priorMoveApplied
            onLineComplete = priorLineComplete
            onIncorrectMove = priorIncorrect
        }

        reset()
        // A saved prefix cannot establish whether an earlier move was undone.
        // White's automatic opener alone still leaves Black at their first turn.
        isPractice = persisted.count > (userSide == .black ? 1 : 0)
        for (move, byUser) in persisted {
            recordApply(move, byUser: byUser)
        }
        if history.count >= line.plies.count, !line.plies.isEmpty {
            // mirror finishLine() but without re-firing onLineComplete
            lastPromptAt = nil
            status = .lineComplete
        } else {
            status = .waitingForUser
            lastPromptAt = Date()
        }
    }

    /// Apply a move and record it in `history`/`preMovePositions`/
    /// `historyByUser` so the three arrays stay the same length.
    /// Callers must not append to `history` directly — go through
    /// this helper.
    private func recordApply(_ move: Move, byUser: Bool) {
        preMovePositions.append(position)
        apply(move, byUser: byUser)
        history.append(move)
        historyByUser.append(byUser)
    }

    /// Same-chess-move identity: compares only the essential fields that
    /// define the move semantically. Full `Move ==` is too strict because
    /// moves produced by `Board.move(pieceAt:to:)` carry different
    /// metadata (e.g. `.capture(piece)` with a piece-square payload,
    /// disambiguation, check state) than moves produced by
    /// `SANParser.parse(...)`, so a legitimate capture played via the
    /// board won't satisfy `==` against the oracle's parsed candidate.
    static func sameChessMove(_ a: Move, _ b: Move) -> Bool {
        return a.start == b.start
            && a.end == b.end
            && a.promotedPiece?.kind == b.promotedPiece?.kind
    }

    /// Apply the next scripted book ply without validating against the
    /// user. Used to auto-play the opening move when the user is playing
    /// black, so the drill board is already waiting on the user's reply.
    /// No-op if the line is exhausted or the next ply cannot be parsed.
    func autoplayNextBookPly(viaShowLine: Bool = false) {
        guard history.count < line.plies.count else { return }
        let ply = line.plies[history.count]
        guard let move = SANParser.parse(move: ply.san, in: position) else { return }
        if viaShowLine || position.sideToMove == userSide.ckColor { isPractice = true }
        recordApply(move, byUser: false)
        if history.count >= line.plies.count {
            // Attribute the completion. Black-side scaffold autoplay
            // never finishes the line (only one ply), so this only
            // tags real show-line driven completions.
            completedViaShowLine = viaShowLine
            finishLine()
        } else {
            status = .waitingForUser
            // the user is now on the clock; discard any pre-autoplay
            // interval (e.g. the 750ms wait the UI uses before firing
            // black-side autoplay) by re-stamping rather than accumulating.
            lastPromptAt = Date()
        }
    }

    /// Shared transition into `.lineComplete`. Stops the user-thinking
    /// clock, bumps the streak on a clean run, fires the one-shot
    /// callback, and sets the status. Callers must have already applied
    /// the final move before invoking.
    private func finishLine() {
        lastPromptAt = nil
        status = .lineComplete
        if isScoredCompletion && completedWithoutMistake { correctStreak += 1 }
        onLineComplete?()
    }

    /// Step back to the position the user was last prompted from. Pops
    /// the most recent user move and the scripted reply that followed it
    /// (if any). No-op when the only moves on the board are non-user
    /// (e.g. the black-side autoplay fired but the user hasn't moved yet)
    /// — popping past that state would silently flip which side the user
    /// controls.
    func undo() {
        // Walk backwards through `preMovePositions` to find the most
        // recent prior position where `sideToMove == userSide` — that's
        // where the user was last on the clock. Pop down to that state.
        //
        // Why this shape: `preMovePositions[k]` is the position BEFORE
        // history[k] was applied. Popping the last (count - k) plies
        // therefore lands us at `preMovePositions[k]`. The smallest k
        // that puts the user back on their clock minimises the pop.
        //
        // Hard invariant on exit: position.sideToMove == userSide. This
        // was the source of the side-swap bug — undoing in the middle
        // of an opponent-replied sequence could leave the user with
        // black pieces draggable in a white-side drill. See CLAUDE.md.
        guard !history.isEmpty else { return }
        let target = userSide.ckColor
        for k in stride(from: history.count - 1, through: 0, by: -1) {
            if preMovePositions[k].sideToMove == target {
                revision += 1
                isPractice = true
                let popCount = history.count - k
                history.removeLast(popCount)
                preMovePositions.removeLast(popCount)
                historyByUser.removeLast(popCount)
                rebuildBoardFromHistory()
                status = .waitingForUser
                lastPromptAt = Date()
                return
            }
        }
        // No earlier state has the user on the clock — we're already
        // at the floor (typically a black-side scaffold consisting of
        // exactly the opening white-opener autoplay). No-op.
    }

    /// Return to the initial position and clear all drill state.
    func reset() {
        revision += 1
        history = []
        preMovePositions = []
        historyByUser = []
        board = Board(position: .standard)
        position = board.position
        status = .waitingForUser
        isPractice = false
        completedWithoutMistake = true
        completedViaShowLine = false
        userThinkingTime = 0
        lastPromptAt = Date()
    }

    /// chesskit's `Board` does not support undo, so we rebuild it
    /// by replaying `history` from the standard starting position.
    /// Promotion moves require the same two-step apply (move →
    /// completePromotion) used in `apply(_:byUser:)`.
    private func rebuildBoardFromHistory() {
        var replay = Board(position: .standard)
        for move in history {
            let pending = replay.move(pieceAt: move.start, to: move.end)
            if case .promotion = replay.state,
               let pending,
               let promo = move.promotedPiece {
                _ = replay.completePromotion(of: pending, to: promo.kind)
            }
        }
        board = replay
        position = board.position
    }
}
