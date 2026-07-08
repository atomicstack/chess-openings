import Foundation

/// The rating band a punish blunder is plausible for. Raw values match the
/// corpus `bands` strings exactly.
enum RatingBand: String, CaseIterable, Codable, Identifiable {
    case beginner, intermediate, advanced, expert

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .beginner: return "beginner (<1000)"
        case .intermediate: return "intermediate (1000–1400)"
        case .advanced: return "advanced (1400–1800)"
        case .expert: return "expert (1800+)"
        }
    }

    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}
