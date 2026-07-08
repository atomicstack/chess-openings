import XCTest
import SwiftData
@testable import Chess_Openings

final class PunishProgressTests: XCTestCase {
    @MainActor
    private func inMemoryContext() throws -> ModelContext {
        let schema = Schema([Opening.self, Line.self, LineProgress.self,
                             UserSettings.self, PersistedPlayoutState.self]) // TODO(Task 5): restore PunishProgress.self
        let c = try ModelContainer(for: schema,
                                   configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        return ModelContext(c)
    }

    @MainActor
    func test_punishRatingBand_defaultsIntermediate_andRoundTrips() throws {
        let s = UserSettings()
        XCTAssertEqual(s.punishRatingBand, .intermediate)
        s.punishRatingBand = .expert
        XCTAssertEqual(s.punishRatingBandRaw, "expert")
        XCTAssertEqual(s.punishRatingBand, .expert)
    }
}
