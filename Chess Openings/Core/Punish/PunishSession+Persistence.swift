import Foundation
import SwiftData

extension PunishSession {
    /// Hook a `PunishSession`'s `onSolved` / `onFailed` callbacks into
    /// SwiftData so a `PunishProgress` row for `(lineStableKey,
    /// blunder.move.uci)` is upserted on every solve/fail. Composes with
    /// any callbacks already attached (e.g. audio); pre-existing closures
    /// are invoked after the persistence step (mirrors
    /// `DrillSession+Persistence.attachProgressTracking`'s `priorComplete`
    /// wrapping).
    @MainActor
    func attachProgressTracking(context: ModelContext) {
        let priorSolved = onSolved
        onSolved = { [weak self] quality in
            guard let self else { priorSolved?(quality); return }
            self.upsertProgress(context: context) { p in
                p.attempts += 1
                p.solves += 1
                p.streak += 1
                p.lastAttemptedAt = .now
                if Self.qualityRank(quality) > Self.qualityRank(p.bestQualityRaw) {
                    p.bestQualityRaw = String(describing: quality)
                }
                if p.streak >= 3 { p.isLearned = true }
            }
            priorSolved?(quality)
        }

        let priorFailed = onFailed
        onFailed = { [weak self] in
            guard let self else { priorFailed?(); return }
            self.upsertProgress(context: context) { p in
                p.attempts += 1
                p.streak = 0
                p.lastAttemptedAt = .now
            }
            priorFailed?()
        }
    }

    /// Fetch the `PunishProgress` row keyed by `(lineStableKey,
    /// blunder.move.uci)`, inserting a fresh one if absent, apply
    /// `mutate`, then save. `context.fetch` failing (should not happen for
    /// an in-process SwiftData store) is treated the same as "not found
    /// yet" rather than silently dropping the update.
    @MainActor
    private func upsertProgress(context: ModelContext, _ mutate: (PunishProgress) -> Void) {
        let key = lineStableKey
        let uci = blunder.move.uci
        let existing = try? context.fetch(FetchDescriptor<PunishProgress>(
            predicate: #Predicate { $0.lineStableKey == key && $0.blunderUci == uci }
        )).first
        let progress = existing ?? PunishProgress(lineStableKey: key, blunderUci: uci)
        if existing == nil {
            context.insert(progress)
        }
        mutate(progress)
        try? context.save()
    }

    /// Ordered (ascending) source of truth for move-quality ranking, so
    /// the `MoveQuality` and `String?` overloads below can never drift
    /// apart. Index in this array == rank.
    private static let qualityOrder: [String] = [
        "miss", "blunder", "mistake", "inaccuracy", "good", "excellent", "best", "brilliant",
    ]

    /// Rank of a `MoveQuality` case — higher is better. Derived from
    /// `qualityOrder` via `String(describing:)`, which for a plain
    /// no-payload enum case yields the bare case name (e.g. `"brilliant"`).
    static func qualityRank(_ quality: MoveQuality) -> Int {
        qualityOrder.firstIndex(of: String(describing: quality)) ?? 0
    }

    /// Rank of a stored `bestQualityRaw` string. `nil` (no quality
    /// recorded yet) ranks below every real quality (`-1`) so the first
    /// solve always sets `bestQualityRaw`. An unrecognised string (should
    /// never happen — `bestQualityRaw` is only ever written by
    /// `attachProgressTracking` itself) also ranks at `-1` rather than
    /// silently matching `.miss`.
    static func qualityRank(_ raw: String?) -> Int {
        guard let raw else { return -1 }
        return qualityOrder.firstIndex(of: raw) ?? -1
    }
}
