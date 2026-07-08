import Foundation
import ChessKit

/// Deterministic test double for `EngineServicing`. Pops moves and
/// evaluations from scripted arrays in order. When the corresponding
/// script runs out, `bestMove` returns `nil` and `evaluate` returns
/// `.cp(0)` so tests fail loudly if they outpace their script.
@MainActor
final class FakeEngineService: EngineServicing {
    var scriptedBestMoves: [String] = []
    var scriptedEvaluations: [EngineEvaluation] = []

    private(set) var bestMoveCalls = 0
    private(set) var evaluateCalls = 0
    private(set) var lastBestMoveSkill: Int?

    // `nonisolated deinit` is REQUIRED: the project's default MainActor
    // isolation (CLAUDE.md's "Default MainActor isolation" section) gives
    // every unmarked class an *isolated* deinit. A caller that constructs
    // `FakeEngineService()` inline and hands it to a failable initializer
    // that returns nil (e.g. `PunishSession.init?`) releases this instance
    // synchronously mid-initializer, before it's ever retained by `self` —
    // that release goes through `swift_task_deinitOnExecutorImpl` for the
    // isolated deinit and crashes with a heap-corruption SIGABRT, even
    // though the caller is already on the main actor. All stored state
    // here is plain value types, so a plain (non-isolated) deinit is safe.
    nonisolated deinit {}

    func bestMove(
        at position: Position,
        skill: Int,
        budget: SearchBudget
    ) async -> EngineDecision? {
        bestMoveCalls += 1
        lastBestMoveSkill = skill
        guard !scriptedBestMoves.isEmpty else { return nil }
        let move = EngineMove(uci: scriptedBestMoves.removeFirst())
        let eval = scriptedEvaluations.isEmpty
            ? nil
            : scriptedEvaluations.removeFirst()
        return EngineDecision(move: move, evaluation: eval)
    }

    func evaluate(
        at position: Position,
        budget: SearchBudget
    ) async -> EngineEvaluation {
        evaluateCalls += 1
        guard !scriptedEvaluations.isEmpty else { return .cp(0) }
        return scriptedEvaluations.removeFirst()
    }
}
