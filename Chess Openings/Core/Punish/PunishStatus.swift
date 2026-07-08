import Foundation

/// Lifecycle of a `PunishSession`. Mirrors `DrillStatus` / `PlayoutStatus`'s
/// shape (see `Core/Drill/DrillStatus.swift`, `Core/Engine/PlayoutStatus.swift`).
enum PunishStatus: Equatable {
    /// The session exists but `bootstrap()` hasn't run yet.
    case notStarted
    /// The opponent's blunder is on the board; the user is on the clock
    /// to find the punishing reply.
    case waitingForUser
    /// The user's move is being graded against the engine.
    case evaluating
    /// The user found (a sufficiently strong) punish; final grade attached.
    case solved(MoveQuality)
    /// The user missed the punish; the refutation line is being shown.
    case showRefutation
}
