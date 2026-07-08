import XCTest
import SwiftData
@testable import Chess_Openings

final class PunishProgressTests: XCTestCase {
    @MainActor
    private func inMemoryContext() throws -> ModelContext {
        let schema = Schema([Opening.self, Line.self, LineProgress.self,
                             UserSettings.self, PersistedPlayoutState.self, PunishProgress.self])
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

    @MainActor
    func test_create_and_fetch_byKey() throws {
        let ctx = try inMemoryContext()
        let p = PunishProgress(lineStableKey: "italian game|masters|f1c4", blunderUci: "d8f6")
        p.attempts = 1; p.solves = 1; p.streak = 1
        ctx.insert(p)
        try ctx.save()

        let all = try ctx.fetch(FetchDescriptor<PunishProgress>())
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.blunderUci, "d8f6")
        XCTAssertEqual(all.first?.streak, 1)
    }
}
