import Foundation
import ChessKit
import Observation

/// Drives a single "punish" drill: fast-forward a book line up to a spot
/// where the opponent has a known band-appropriate blunder available,
/// play that blunder, then let the user try to find the punishing reply.
///
/// Structurally parallel to `DrillSession` / `EnginePlayoutSession` (see
/// CLAUDE.md's "two concurrent session machines" section) — same
/// `history` / `historyByUser` / `preMovePositions` triple, same
/// `onMoveApplied` callback shape, same chesskit promotion two-step.
@Observable
@MainActor
final class PunishSession {
    let line: LineSnapshot
    let lineStableKey: String
    let corpus: PunishCorpus
    let band: RatingBand
    let userSide: Side
    let engine: EngineServicing

    private(set) var position: Position
    private(set) var history: [Move]
    private(set) var historyByUser: [Bool]
    private(set) var preMovePositions: [Position]
    private(set) var status: PunishStatus
    /// The blunder chosen at init — the opponent move `bootstrap()` will
    /// play in place of the book continuation at the chosen slot.
    private(set) var blunder: PunishCorpus.Blunder
    /// FEN of the position immediately before `blunder` is played (i.e.
    /// the corpus lookup key), for callers that want to re-query the
    /// corpus (e.g. to render the book move that was skipped).
    private(set) var blunderPositionFEN: String

    /// Fires after every move applied to the board — lead-up book plies
    /// and the opponent's blunder during `bootstrap()`, and (in later
    /// tasks) the user's punish attempt. Same contract as
    /// `DrillSession.onMoveApplied` / `EnginePlayoutSession.onMoveApplied`
    /// so the existing audio plumbing works unchanged.
    var onMoveApplied: ((Move, Position, Position, Bool) -> Void)?

    /// Fires immediately after `submit` transitions to `.solved(quality)`
    /// — i.e. the user found a sufficiently strong punishing reply.
    /// `PunishSession+Persistence.attachProgressTracking` wires this to
    /// upsert a `PunishProgress` row; composes with any pre-existing
    /// closure rather than overwriting it (mirrors `DrillSession`'s
    /// `onLineComplete` composition pattern).
    var onSolved: ((MoveQuality) -> Void)?

    /// Fires immediately after `submit` transitions to `.showRefutation`
    /// — i.e. the user missed the punish. Same composition contract as
    /// `onSolved`.
    var onFailed: (() -> Void)?

    /// The book plies to autoplay before the blunder — everything in
    /// `line.plies` up to (not including) the chosen opponent slot.
    private let leadUpPlies: [BookPly]

    /// Centipawn threshold (user pov) at or above which a punishing
    /// reply counts as "solved" rather than triggering show-and-retry.
    var winThresholdCp: Int = 150

    // Defensive `nonisolated deinit`, matching CLAUDE.md's "Default
    // MainActor isolation" guidance: the project's default MainActor
    // isolation gives every unmarked class an *isolated* deinit. The
    // real crash this task hit (see `FakeEngineService.deinit` for the
    // full story) turned out to live in a stored *parameter* — `engine`
    // — being released bare mid-initializer when `init?` returned `nil`
    // before `self.engine = engine` ran, not in this type's own deinit.
    // Kept here anyway as cheap insurance: nothing in `PunishSession`
    // needs actor-isolated teardown, so a plain deinit is strictly
    // safer if some future caller ever discards a `PunishSession`
    // synchronously (e.g. reassigning a `@State var session: PunishSession?`).
    nonisolated deinit {}

    /// Locate a band-appropriate blunder slot in `line` and prepare a
    /// session that will play up to it. Returns `nil` if the line has no
    /// opponent-to-move position with a `band` blunder anywhere in it.
    ///
    /// A "slot" is a ply index `i` where `line.plies[i]` is the
    /// opponent's move (the position *before* it is NOT `userSide` to
    /// move) AND that pre-move position has at least one `band` blunder
    /// in `corpus`. When multiple slots qualify, `pick(candidateCount)`
    /// chooses which one to use (default: the first).
    init?(
        line: LineSnapshot,
        lineStableKey: String,
        corpus: PunishCorpus,
        band: RatingBand,
        userSide: Side,
        engine: EngineServicing,
        pick: (Int) -> Int = { _ in 0 }
    ) {
        var board = Board(position: .standard)
        var candidates: [(sliceCount: Int, fen: String, blunder: PunishCorpus.Blunder)] = []
        for (i, ply) in line.plies.enumerated() {
            let preFEN = board.position.fen
            let moverIsUser = board.position.sideToMove == userSide.ckColor
            if !moverIsUser {
                let bandBlunders = corpus.blunders(atRawFEN: preFEN, band: band)
                if let chosen = bandBlunders.first {
                    candidates.append((sliceCount: i, fen: preFEN, blunder: chosen))
                }
            }
            // Advance with the actual book move regardless of whether
            // this slot qualified — later slots are still detected
            // against the real line, not the substituted blunder.
            Self.applySan(ply.san, to: &board)
        }
        guard !candidates.isEmpty else { return nil }
        let index = min(max(pick(candidates.count), 0), candidates.count - 1)
        let chosen = candidates[index]

        self.line = line
        self.lineStableKey = lineStableKey
        self.corpus = corpus
        self.band = band
        self.userSide = userSide
        self.engine = engine
        self.blunder = chosen.blunder
        self.blunderPositionFEN = chosen.fen
        self.leadUpPlies = Array(line.plies.prefix(chosen.sliceCount))

        self.position = .standard
        self.history = []
        self.historyByUser = []
        self.preMovePositions = []
        self.status = .notStarted
    }

    /// Fast-forwards the board through `leadUpPlies` (firing
    /// `onMoveApplied` for each, `byUser` reflecting whose move it was),
    /// then plays the opponent's blunder move. Ends with
    /// `status == .waitingForUser` and `position.sideToMove == userSide`
    /// — the opponent just moved, so it's the user's turn.
    ///
    /// Fails safe: if any lead-up ply or the blunder itself can't be
    /// applied (corrupt/unparseable corpus SAN — should never happen, but
    /// see CLAUDE.md's "Never let the user control the wrong side"), the
    /// method returns early and `status` stays `.notStarted`. It must
    /// never claim `.waitingForUser` unless the blunder actually landed
    /// and it is genuinely `userSide`'s turn.
    func bootstrap() async {
        var board = Board(position: .standard)
        for ply in leadUpPlies {
            let pre = board.position
            guard let committed = Self.applySan(ply.san, to: &board) else {
                // fail-safe: corrupt corpus should never reach here; never
                // claim it's the user's turn on a bad apply.
                return
            }
            let post = board.position
            record(committed, pre: pre, post: post, byUser: pre.sideToMove == userSide.ckColor)
        }
        let pre = board.position
        guard let committed = Self.applySan(blunder.move.san, to: &board) else {
            // fail-safe: corrupt corpus should never reach here; never
            // claim it's the user's turn on a bad apply.
            return
        }
        let post = board.position
        record(committed, pre: pre, post: post, byUser: false)
        guard post.sideToMove == userSide.ckColor else {
            // fail-safe: blunder applied but somehow left the wrong side
            // to move — should never happen, but never claim otherwise.
            return
        }
        status = .waitingForUser
    }

    /// The refutation principal variation the corpus recorded for the
    /// current blunder — exposed for the "show and retry" UI to render
    /// after a missed punish. Corresponds to `blunder.refutation.pv`.
    func revealRefutationPV() -> [PunishCorpus.Move] {
        blunder.refutation.pv
    }

    /// Normalise an `EngineEvaluation` to a single signed centipawn
    /// integer so it can be compared/subtracted like `MoveQuality.classify`
    /// expects. Mate scores are folded onto the same cp scale, offset by
    /// `mateScale` so they always outrank any realistic material cp score
    /// while still ordering faster mates as more extreme than slower ones.
    static func cp(_ e: EngineEvaluation, mateScale: Int = 100_000) -> Int {
        switch e {
        case .cp(let v): return v
        case .mate(let n): return n >= 0 ? mateScale - n : -mateScale - n
        }
    }

    /// Same mate-scaling convention as `cp(_:mateScale:)`, applied to a
    /// corpus `Candidate`'s pre-computed eval instead of a live
    /// `EngineEvaluation`: mate takes priority when present, folded onto
    /// the same cp scale (positive = user mates in `m`, negative = user
    /// gets mated in `m`); otherwise the plain cached `evalCp`.
    static func resolvedCp(_ c: PunishCorpus.Candidate) -> Int {
        if let m = c.mateIn { return m >= 0 ? 100_000 - m : -100_000 - m }
        return c.evalCp
    }

    /// Grades the user's attempted punish. Rebuilds a fresh `Board` at
    /// the current position (replaying `history`), applies `move`, and
    /// grades it — instantly via the corpus's cached candidate table when
    /// possible, falling back to a live engine evaluation only when the
    /// blunder has no cached candidates (defensive: never true for a
    /// shipped v2 corpus).
    ///
    /// Priority order:
    /// 1. **Refutation fast-path** — the user played the corpus's
    ///    canonical best reply. Instant, no engine.
    /// 2. **Candidate-table lookup** — `blunder.candidates` (v2 corpus)
    ///    has a cached eval for every plausible reply. If the user's move
    ///    is in the table, grade off the cached eval. Instant, no engine.
    /// 3. **Live-eval fallback** — only reached when `blunder.candidates`
    ///    is empty (v1 corpus, or a v2 blunder with a genuinely uncached
    ///    move). This is the only branch that sets `status = .evaluating`
    ///    and awaits `engine.evaluate` — the "checking your move" spinner
    ///    only ever appears here.
    ///
    /// Live eval convention (fallback only): `engine.evaluate` scores
    /// from the pov of whoever is to move in the position handed to it.
    /// After the user's move it's the OPPONENT to move, so the raw score
    /// is from the opponent's pov — negate it to get the user's pov
    /// before comparing against `blunder.refutation.evalAfterCp` (which
    /// is recorded user-pov by the corpus).
    ///
    /// - `userPOV >= winThresholdCp`: the move is committed to history
    ///   (same `record` path as `bootstrap`, so `onMoveApplied` fires
    ///   and audio/UI stay in sync) and `status = .solved(quality)`.
    /// - otherwise: the move is discarded. `position`/`history` are left
    ///   untouched at the blunder position — `position.sideToMove` is
    ///   therefore still `userSide`, preserving CLAUDE.md's "never let
    ///   the user control the wrong side" invariant through show-and-retry.
    func submit(_ move: Move) async {
        guard status == .waitingForUser else { return }

        let pre = position
        var board = boardFromHistory()
        let committed = Self.applyMove(move, to: &board)
        let post = board.position
        let bestUserPOV = blunder.refutation.evalAfterCp

        // Fast path: the user played the canonically best move — the
        // refutation already cached in the corpus. Its evaluation IS the
        // stored `evalAfterCp`, so we can grade and accept it WITHOUT a
        // live engine query. This is the common "correct" case, and
        // short-circuiting it keeps the verdict instant instead of
        // waiting on a depth-12 stockfish search. The refutation is the
        // puzzle's defined answer, so it always counts as solved.
        if isRefutationMove(move, in: pre) {
            finishSolved(committed: committed, pre: pre, post: post,
                         userPOV: bestUserPOV, bestUserPOV: bestUserPOV)
            return
        }

        // Instant path: the corpus cached a top-N candidate table for this
        // blunder (v2 corpus). Look the user's move up in it — no engine,
        // no `.evaluating` spinner, either way.
        if !blunder.candidates.isEmpty {
            let bestPOV = Self.resolvedCp(blunder.candidates[0])
            if let cand = blunder.candidates.first(where: { candidateMatches($0, move, in: pre) }),
               Self.resolvedCp(cand) >= winThresholdCp {
                finishSolved(committed: committed, pre: pre, post: post,
                             userPOV: Self.resolvedCp(cand), bestUserPOV: bestPOV)
            } else {
                // Not in the table, or in the table but below threshold:
                // reject. Do not touch history/position.
                status = .showRefutation
                onFailed?()
            }
            return
        }

        // Slow path (fallback): no cached candidates for this blunder, so
        // an arbitrary user move needs a live evaluation to know whether
        // it's winning enough to accept. This is the ONLY branch that
        // shows the "checking your move" spinner.
        status = .evaluating
        let raw = await engine.evaluate(at: post, budget: .depth(12))
        let userPOV = -Self.cp(raw)

        if userPOV >= winThresholdCp {
            finishSolved(committed: committed, pre: pre, post: post,
                         userPOV: userPOV, bestUserPOV: bestUserPOV)
        } else {
            // Reject: do not touch history/position — the session stays
            // at the blunder position with the user still to move.
            status = .showRefutation
            onFailed?()
        }
    }

    /// Grade an accepted move (fast or slow path) and transition to
    /// `.solved`. `userPOV` is the resulting eval from the user's point
    /// of view; on the fast path it equals `bestUserPOV` (the user played
    /// the best move), so the quality resolves to `.best`/`.brilliant`.
    private func finishSolved(committed: Move, pre: Position, post: Position,
                              userPOV: Int, bestUserPOV: Int) {
        let brilliant = isBrilliantCandidate(
            userMove: committed,
            pre: pre,
            post: post,
            userSide: userSide,
            bestUci: blunder.refutation.pv.first?.uci,
            bestEvalCp: bestUserPOV,
            actualEvalCp: userPOV
        )
        let quality = MoveQuality.classify(
            bestEvalCp: bestUserPOV,
            actualEvalCp: userPOV,
            bestEvalIsWinning: bestUserPOV >= winThresholdCp,
            isBrilliantCandidate: brilliant
        )
        record(committed, pre: pre, post: post, byUser: true)
        status = .solved(quality)
        onSolved?(quality)
    }

    /// True when `move` is the corpus refutation's first move. Compared by
    /// parsing the stored SAN in `pre` and matching start/end/promotion,
    /// so it's robust to UCI castling-convention differences.
    private func isRefutationMove(_ move: Move, in pre: Position) -> Bool {
        guard let san = blunder.refutation.pv.first?.san,
              let ref = SANParser.parse(move: san, in: pre) else { return false }
        return ref.start == move.start
            && ref.end == move.end
            && ref.promotedPiece?.kind == move.promotedPiece?.kind
    }

    /// True when `move` matches a cached candidate's SAN, parsed in `pre`
    /// and compared by start/end/promotion (mirrors `isRefutationMove`, so
    /// it's equally robust to UCI castling-convention differences).
    private func candidateMatches(_ candidate: PunishCorpus.Candidate, _ move: Move, in pre: Position) -> Bool {
        guard let cand = SANParser.parse(move: candidate.san, in: pre) else { return false }
        return cand.start == move.start
            && cand.end == move.end
            && cand.promotedPiece?.kind == move.promotedPiece?.kind
    }

    /// Returns from `.showRefutation` to `.waitingForUser` at the blunder
    /// position so the user can try the punish again. No board mutation is
    /// needed: `submit`'s losing path never records the rejected move, so
    /// `position` is already the blunder position with
    /// `position.sideToMove == userSide` (see CLAUDE.md's "Never let the
    /// user control the wrong side").
    func retry() {
        guard status == .showRefutation else { return }
        status = .waitingForUser
    }

    /// Pops the user's punishing move back off `.solved`, returning to the
    /// blunder position at `.waitingForUser`. No-op unless the session is
    /// currently `.solved` and the most recent history entry is the user's
    /// (it always is on this path, but the guard keeps the invariant
    /// explicit rather than assumed).
    ///
    /// Invariant (CLAUDE.md's "Never let the user control the wrong side"):
    /// the only move ever popped here is the user's own punishing move, so
    /// unwinding to `preMovePositions.last` — the blunder position, which
    /// `bootstrap()` already established has `sideToMove == userSide` —
    /// always lands back on the user's turn, never the opponent's.
    func undo() {
        guard case .solved = status else { return }
        guard let lastIsUser = historyByUser.last, lastIsUser else { return }
        history.removeLast()
        historyByUser.removeLast()
        position = preMovePositions.removeLast()
        status = .waitingForUser
    }

    /// Rebuild a `Board` at the session's current position by replaying
    /// `history` from the standard starting position (mirrors
    /// `DrillSession.rebuildBoardFromHistory` / `EnginePlayoutSession.
    /// rebuildBoardFromHistory(from:)`; `PunishSession` always starts its
    /// own board from `.standard`, same as `bootstrap()`).
    private func boardFromHistory() -> Board {
        var board = Board(position: .standard)
        for move in history {
            Self.applyMove(move, to: &board)
        }
        return board
    }

    /// Apply a chesskit `Move` object (as opposed to a SAN string —
    /// see `applySan` below) to `board`, following the required
    /// promotion two-step (CLAUDE.md's "Promotion: two-step or you'll
    /// ship the bug a third time"): `board.move(pieceAt:to:)` only
    /// half-applies a promotion, so if `board.state` parks at
    /// `.promotion(_)` we must follow up with `completePromotion`.
    /// Returns the chesskit-processed move (capture/castle/check
    /// metadata populated) for callers that forward it via
    /// `onMoveApplied` or brilliant-move heuristics.
    @discardableResult
    private static func applyMove(_ move: Move, to board: inout Board) -> Move {
        let pending = board.move(pieceAt: move.start, to: move.end)
        var committed = pending ?? move
        if case .promotion = board.state,
           let pending,
           let promo = move.promotedPiece {
            committed = board.completePromotion(of: pending, to: promo.kind)
        }
        return committed
    }

    /// Append a played move to the parallel history arrays, update
    /// `position`, and notify `onMoveApplied`. Callers must not mutate
    /// `history` / `preMovePositions` / `historyByUser` directly.
    private func record(_ move: Move, pre: Position, post: Position, byUser: Bool) {
        preMovePositions.append(pre)
        history.append(move)
        historyByUser.append(byUser)
        position = post
        onMoveApplied?(move, pre, post, byUser)
    }

    /// Apply a SAN move to `board`, following the required chesskit
    /// promotion two-step (mirrors `DrillSession.apply` / `.autoplayNextBookPly`
    /// — see CLAUDE.md's "Promotion: two-step or you'll ship the bug a
    /// third time"). `board.move(pieceAt:to:)` only half-applies a
    /// promotion; if `board.state` parks at `.promotion(_)` we must
    /// follow up with `completePromotion` to fully commit it. Returns the
    /// chesskit-processed move (carrying capture/castle/check metadata)
    /// so callers can forward it via `onMoveApplied`, or `nil` if `san`
    /// doesn't parse/apply in the current position.
    @discardableResult
    private static func applySan(_ san: String, to board: inout Board) -> Move? {
        guard let move = SANParser.parse(move: san, in: board.position) else { return nil }
        let pending = board.move(pieceAt: move.start, to: move.end)
        var committed = pending ?? move
        if case .promotion = board.state,
           let pending,
           let promo = move.promotedPiece {
            committed = board.completePromotion(of: pending, to: promo.kind)
        }
        return committed
    }
}
