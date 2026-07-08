import XCTest
import SwiftData
@testable import Chess_Openings

/// Locks in the collision guarantee that pass 2 introduces: a drill/
/// playout saved row and a punish-playout saved row for the SAME
/// (openingId, lineId) must coexist and never select or clobber each
/// other. `PersistedPlayoutState.match`/`all` are the phase-scoped
/// helpers both `DrillView` and `PunishDrillView` route their lookups
/// through.
final class PersistedPlayoutMatchingTests: XCTestCase {
    @MainActor
    private func inMemoryContext() throws -> ModelContext {
        let schema = Schema([Opening.self, Line.self, LineProgress.self,
                             UserSettings.self, PersistedPlayoutState.self, PunishProgress.self])
        let c = try ModelContainer(for: schema,
                                   configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        return ModelContext(c)
    }

    private func makeRow(
        openingId: UUID,
        lineId: UUID,
        phase: PersistedPlayoutState.Phase?,
        savedAt: Date
    ) -> PersistedPlayoutState {
        let row = PersistedPlayoutState(
            openingId: openingId,
            lineId: lineId,
            startingFEN: Position.standard.fen,
            userSideRaw: "white",
            engineLevel: 10,
            movesData: Data(),
            phase: phase ?? .playout,
            savedAt: savedAt
        )
        // Legacy rows are simulated by nil-ing the raw column directly —
        // the public initialiser always writes a phase, so this is the
        // only way to reproduce a pre-migration row in a test.
        if phase == nil {
            row.phase = nil
        }
        return row
    }

    @MainActor
    func test_drillAndPunishRowsCoexist_forSameLine() throws {
        let openingId = UUID()
        let lineId = UUID()
        let ctx = try inMemoryContext()
        let drillRow = makeRow(openingId: openingId, lineId: lineId, phase: .playout, savedAt: Date(timeIntervalSince1970: 1))
        let punishRow = makeRow(openingId: openingId, lineId: lineId, phase: .punishPlayout, savedAt: Date(timeIntervalSince1970: 1))
        ctx.insert(drillRow)
        ctx.insert(punishRow)
        try ctx.save()

        let all = try ctx.fetch(FetchDescriptor<PersistedPlayoutState>())
        XCTAssertEqual(all.count, 2)

        let drillMatch = PersistedPlayoutState.match(in: all, openingId: openingId, lineId: lineId, phases: [.drill, .playout])
        let punishMatch = PersistedPlayoutState.match(in: all, openingId: openingId, lineId: lineId, phases: [.punishPlayout])

        XCTAssertTrue(drillMatch === drillRow)
        XCTAssertTrue(punishMatch === punishRow)
        XCTAssertFalse(drillMatch === punishRow)
        XCTAssertFalse(punishMatch === drillRow)
    }

    @MainActor
    func test_clearByPhaseFamily_leavesOtherFamily() throws {
        let openingId = UUID()
        let lineId = UUID()
        let ctx = try inMemoryContext()
        let drillRow = makeRow(openingId: openingId, lineId: lineId, phase: .playout, savedAt: Date(timeIntervalSince1970: 1))
        let punishRow = makeRow(openingId: openingId, lineId: lineId, phase: .punishPlayout, savedAt: Date(timeIntervalSince1970: 1))
        ctx.insert(drillRow)
        ctx.insert(punishRow)
        try ctx.save()

        let all = try ctx.fetch(FetchDescriptor<PersistedPlayoutState>())
        let punishOnly = PersistedPlayoutState.all(in: all, openingId: openingId, lineId: lineId, phases: [.punishPlayout])
        XCTAssertEqual(punishOnly.count, 1)
        XCTAssertTrue(punishOnly.first === punishRow)

        for row in punishOnly { ctx.delete(row) }
        try ctx.save()

        let remaining = try ctx.fetch(FetchDescriptor<PersistedPlayoutState>())
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.phaseKind, .playout)

        // and vice-versa: clearing the drill/playout family leaves the
        // (already-deleted-in-this-scenario) punish family untouched —
        // re-verify symmetrically with a fresh pair.
        let openingId2 = UUID()
        let lineId2 = UUID()
        let drillRow2 = makeRow(openingId: openingId2, lineId: lineId2, phase: .drill, savedAt: Date(timeIntervalSince1970: 1))
        let punishRow2 = makeRow(openingId: openingId2, lineId: lineId2, phase: .punishPlayout, savedAt: Date(timeIntervalSince1970: 1))
        ctx.insert(drillRow2)
        ctx.insert(punishRow2)
        try ctx.save()

        let all2 = try ctx.fetch(FetchDescriptor<PersistedPlayoutState>())
        let drillFamily2 = PersistedPlayoutState.all(in: all2, openingId: openingId2, lineId: lineId2, phases: [.drill, .playout])
        XCTAssertEqual(drillFamily2.count, 1)
        for row in drillFamily2 { ctx.delete(row) }
        try ctx.save()

        let remaining2 = try ctx.fetch(FetchDescriptor<PersistedPlayoutState>())
        let punishStillThere = remaining2.contains { $0.openingId == openingId2 && $0.lineId == lineId2 && $0.phaseKind == .punishPlayout }
        XCTAssertTrue(punishStillThere)
    }

    @MainActor
    func test_match_returnsMostRecent_bySavedAt() throws {
        let openingId = UUID()
        let lineId = UUID()
        let ctx = try inMemoryContext()
        let older = makeRow(openingId: openingId, lineId: lineId, phase: .punishPlayout, savedAt: Date(timeIntervalSince1970: 1))
        let newer = makeRow(openingId: openingId, lineId: lineId, phase: .punishPlayout, savedAt: Date(timeIntervalSince1970: 2))
        ctx.insert(older)
        ctx.insert(newer)
        try ctx.save()

        let all = try ctx.fetch(FetchDescriptor<PersistedPlayoutState>())
        let match = PersistedPlayoutState.match(in: all, openingId: openingId, lineId: lineId, phases: [.punishPlayout])
        XCTAssertTrue(match === newer)
    }

    @MainActor
    func test_legacyRow_withNilPhase_treatedAsPlayout_notPunish() throws {
        let openingId = UUID()
        let lineId = UUID()
        let ctx = try inMemoryContext()
        let legacy = makeRow(openingId: openingId, lineId: lineId, phase: nil, savedAt: Date(timeIntervalSince1970: 1))
        XCTAssertNil(legacy.phase)
        XCTAssertEqual(legacy.phaseKind, .playout)
        ctx.insert(legacy)
        try ctx.save()

        let all = try ctx.fetch(FetchDescriptor<PersistedPlayoutState>())
        let drillMatch = PersistedPlayoutState.match(in: all, openingId: openingId, lineId: lineId, phases: [.drill, .playout])
        let punishMatch = PersistedPlayoutState.match(in: all, openingId: openingId, lineId: lineId, phases: [.punishPlayout])
        XCTAssertTrue(drillMatch === legacy)
        XCTAssertNil(punishMatch)
    }
}
