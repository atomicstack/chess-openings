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

// MARK: - Task 10: PunishSession+Persistence

extension PunishProgressTests {
    @MainActor
    func test_solve_incrementsProgress() async throws {
        let ctx = try inMemoryContext()
        let fake = FakeEngineService()
        // after the user's move it's black to move; a strongly +white position
        // reads as negative from black's POV. -180 (black POV) -> +180 user POV >= 150.
        fake.scriptedEvaluations = [.cp(-180)]
        let s = try await PunishTestFixtures.session(engine: fake)
        s.attachProgressTracking(context: ctx)

        let refuting = try PunishTestFixtures.move("b1c3", in: s.position)   // Nc3
        await s.submit(refuting)
        guard case .solved = s.status else { return XCTFail("expected solved, got \(s.status)") }

        let key = s.lineStableKey, uci = s.blunder.move.uci
        let all = try ctx.fetch(FetchDescriptor<PunishProgress>(
            predicate: #Predicate { $0.lineStableKey == key && $0.blunderUci == uci }))
        XCTAssertEqual(all.count, 1)
        let progress = try XCTUnwrap(all.first)
        XCTAssertEqual(progress.attempts, 1)
        XCTAssertEqual(progress.solves, 1)
        XCTAssertEqual(progress.streak, 1)
        XCTAssertNotNil(progress.bestQualityRaw)
        XCTAssertNotNil(progress.lastAttemptedAt)
    }

    @MainActor
    func test_fail_incrementsAttempts_andResetsStreak() async throws {
        let ctx = try inMemoryContext()
        let fake = FakeEngineService()
        fake.scriptedEvaluations = [.cp(20)]   // black-POV +20 -> user POV -20, not winning
        let s = try await PunishTestFixtures.session(engine: fake)
        s.attachProgressTracking(context: ctx)

        let weak = try PunishTestFixtures.move("a2a3", in: s.position)
        await s.submit(weak)
        XCTAssertEqual(s.status, .showRefutation)

        let key = s.lineStableKey, uci = s.blunder.move.uci
        let all = try ctx.fetch(FetchDescriptor<PunishProgress>(
            predicate: #Predicate { $0.lineStableKey == key && $0.blunderUci == uci }))
        XCTAssertEqual(all.count, 1)
        let progress = try XCTUnwrap(all.first)
        XCTAssertEqual(progress.attempts, 1)
        XCTAssertEqual(progress.solves, 0)
        XCTAssertEqual(progress.streak, 0)
    }

    // Composition: an existing onSolved/onFailed closure (e.g. audio, set
    // before attachProgressTracking is called) must still fire after the
    // persistence step — mirrors DrillSession+Persistence's priorComplete
    // wrapping.
    @MainActor
    func test_attachProgressTracking_composesWithPriorHooks() async throws {
        let ctx = try inMemoryContext()
        let fake = FakeEngineService()
        fake.scriptedEvaluations = [.cp(-180)]
        let s = try await PunishTestFixtures.session(engine: fake)

        var priorSolvedFired = false
        var priorFailedFired = false
        s.onSolved = { _ in priorSolvedFired = true }
        s.onFailed = { priorFailedFired = true }
        s.attachProgressTracking(context: ctx)

        let refuting = try PunishTestFixtures.move("b1c3", in: s.position)
        await s.submit(refuting)
        XCTAssertTrue(priorSolvedFired)
        XCTAssertFalse(priorFailedFired)
    }

    @MainActor
    func test_qualityRank_ordersAscending_andNilRanksLowest() {
        let order: [MoveQuality] = [.miss, .blunder, .mistake, .inaccuracy, .good, .excellent, .best, .brilliant]
        for i in 1..<order.count {
            XCTAssertLessThan(PunishSession.qualityRank(order[i - 1]), PunishSession.qualityRank(order[i]))
        }
        for q in order {
            XCTAssertLessThan(PunishSession.qualityRank(String?.none), PunishSession.qualityRank(String(describing: q)))
        }
        // the string overload must agree with the MoveQuality overload for every case.
        for q in order {
            XCTAssertEqual(PunishSession.qualityRank(q), PunishSession.qualityRank(String(describing: q)))
        }
    }
}
