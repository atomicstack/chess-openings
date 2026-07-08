import Foundation
import SwiftData

/// Snapshot of an in-progress session — either a mid-drill or a
/// mid-playout — so the app can resume from where the user left off
/// after a restart or a fresh install/upgrade. Written every time the
/// session's history changes and cleared when the user exits or the
/// game ends.
///
/// The snapshot is intentionally minimal — what's needed to navigate
/// the user back to the right line and replay the moves into a fresh
/// session. One row per `(openingId, lineId)` pair, and the row's
/// `phase` distinguishes which kind of session it represents.
///
/// Name kept as `PersistedPlayoutState` because renaming a `@Model`
/// breaks SwiftData migration; semantically it now persists either
/// session type.
@Model
final class PersistedPlayoutState {
    var openingId: UUID
    var lineId: UUID
    /// FEN of the position the session started from. For a playout
    /// snapshot this is the drill's final position. For a drill
    /// snapshot it's the standard starting position.
    var startingFEN: String
    /// `"white"` or `"black"` — the user's side. Stored as raw so
    /// SwiftData doesn't need a custom enum codec.
    var userSideRaw: String
    /// 0…20 skill at which the engine plays its replies. Unused but
    /// preserved for drill snapshots.
    var engineLevel: Int
    /// JSON-encoded `[StoredMove]`. For playout snapshots this is the
    /// playout history; for drill snapshots it's the drill history.
    /// Same approach the project already uses for `Line.pliesData`.
    var movesData: Data
    /// JSON-encoded `[StoredMove]` of the drill moves that preceded a
    /// playout tear-off — i.e. the book/user moves leading up to
    /// `startingFEN`. Lets a relaunch rebuild the drill prefix to the
    /// exact position the playout began from, which matters now that a
    /// playout can be started mid-line (not just at line-complete).
    /// `nil` on drill snapshots and on legacy playout rows written
    /// before this column existed — those fall back to replaying the
    /// whole book line (correct, because they could only have started
    /// at line-complete).
    var prefixMovesData: Data?
    /// `"drill"` or `"playout"`. Optional for migration safety —
    /// rows written by earlier app versions don't have this column
    /// and are treated as playout snapshots (which is what they were).
    var phase: String?
    var savedAt: Date

    init(
        openingId: UUID,
        lineId: UUID,
        startingFEN: String,
        userSideRaw: String,
        engineLevel: Int,
        movesData: Data,
        prefixMovesData: Data? = nil,
        phase: Phase = .playout,
        savedAt: Date = .init()
    ) {
        self.openingId = openingId
        self.lineId = lineId
        self.startingFEN = startingFEN
        self.userSideRaw = userSideRaw
        self.engineLevel = engineLevel
        self.movesData = movesData
        self.prefixMovesData = prefixMovesData
        self.phase = phase.rawValue
        self.savedAt = savedAt
    }

    /// Decoded moves. Returns `[]` on malformed payloads (defensive
    /// against corrupted on-disk state).
    var moves: [StoredMove] {
        get { (try? JSONDecoder().decode([StoredMove].self, from: movesData)) ?? [] }
        set { movesData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    /// Decoded drill prefix, or `nil` if this row predates the column
    /// (legacy playout snapshot) or carries no prefix. `[]` on a
    /// malformed payload is treated as "no usable prefix" by callers.
    var prefixMoves: [StoredMove]? {
        get {
            guard let data = prefixMovesData else { return nil }
            return (try? JSONDecoder().decode([StoredMove].self, from: data)) ?? []
        }
        set { prefixMovesData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    /// Typed view of `phase`. Defaults to `.playout` for legacy rows
    /// (where the column is nil) so the existing resume path keeps
    /// working without a migration step.
    var phaseKind: Phase {
        Phase(rawValue: phase ?? Phase.playout.rawValue) ?? .playout
    }

    enum Phase: String {
        case drill
        case playout
        /// A "play vs engine" tear-off started from a punish-mode
        /// puzzle. Distinct from `.playout` (drill's tear-off) so a
        /// punish and a drill playout for the SAME (openingId, lineId)
        /// can coexist without one clobbering or auto-resuming the
        /// other — see `match`/`all` below.
        case punishPlayout
    }
}

extension PersistedPlayoutState {
    /// Most-recent saved row for this line whose phase is in `phases`.
    /// Callers scope this to the phase family they own — drill/playout
    /// code passes `[.drill, .playout]`, punish passes
    /// `[.punishPlayout]` — so the two never see each other's rows even
    /// when they share an `(openingId, lineId)`.
    static func match(
        in rows: [PersistedPlayoutState],
        openingId: UUID,
        lineId: UUID,
        phases: Set<Phase>
    ) -> PersistedPlayoutState? {
        rows
            .filter { $0.openingId == openingId && $0.lineId == lineId && phases.contains($0.phaseKind) }
            .max { $0.savedAt < $1.savedAt }
    }

    /// All saved rows for this line whose phase is in `phases`. Used
    /// for phase-scoped cleanup (e.g. clearing a finished game without
    /// touching the other phase family's row for the same line).
    static func all(
        in rows: [PersistedPlayoutState],
        openingId: UUID,
        lineId: UUID,
        phases: Set<Phase>
    ) -> [PersistedPlayoutState] {
        rows.filter { $0.openingId == openingId && $0.lineId == lineId && phases.contains($0.phaseKind) }
    }
}
