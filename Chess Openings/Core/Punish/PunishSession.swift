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

    /// The book plies to autoplay before the blunder — everything in
    /// `line.plies` up to (not including) the chosen opponent slot.
    private let leadUpPlies: [BookPly]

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
