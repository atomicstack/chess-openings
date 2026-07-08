import Foundation
import SwiftData

/// Per-blunder punish progress, keyed by (line stableKey + blunder uci).
@Model
final class PunishProgress {
    var lineStableKey: String
    var blunderUci: String
    var attempts: Int
    var solves: Int
    var bestQualityRaw: String?
    var streak: Int
    var isLearned: Bool
    var lastAttemptedAt: Date?

    init(lineStableKey: String, blunderUci: String) {
        self.lineStableKey = lineStableKey
        self.blunderUci = blunderUci
        self.attempts = 0
        self.solves = 0
        self.bestQualityRaw = nil
        self.streak = 0
        self.isLearned = false
        self.lastAttemptedAt = nil
    }

    static func key(lineStableKey: String, blunderUci: String) -> String {
        "\(lineStableKey)#\(blunderUci)"
    }
}
