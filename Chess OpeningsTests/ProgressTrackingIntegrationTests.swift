import XCTest
import SwiftData
import ChessKit
@testable import Chess_Openings

/// Verifies the wiring between `DrillSession` and `ProgressService`.
///
/// The bug these tests cover: prior to fix, completing a drill line in
/// the app updated the session's in-memory `correctStreak` but never
/// persisted via `ProgressService`, so `line.mastery` was untouched
/// after the user navigated away. Mastery, streaks, and the mistake
/// log were effectively dead state.
@MainActor
final class ProgressTrackingIntegrationTests: XCTestCase {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Opening.self,
            Line.self,
            LineProgress.self,
            UserSettings.self,
        ])
        let cfg = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [cfg])
        return ModelContext(container)
    }

    private func makePersistedLine(in ctx: ModelContext, plies: [BookPly]) -> Line {
        let line = Line(name: "t", plies: plies)
        ctx.insert(line)
        return line
    }

    private func trackedDrill(in context: ModelContext, side: Side = .white) -> (Line, DrillSession) {
        let plies = ["e4", "e5", "Nf3", "Nc6"].map { BookPly(san: $0, uci: "0000") }
        let line = makePersistedLine(in: context, plies: plies)
        let session = DrillSession(
            line: LineSnapshot(plies: plies), oracle: LineBookOracle(plies: plies),
            mode: .strict, masteryThreshold: 2, userSide: side
        )
        session.attachProgressTracking(line: line, threshold: 2, context: context)
        return (line, session)
    }

    func test_replaying_final_move_cannot_earn_mastery() async throws {
        let ctx = try makeContext()
        let (line, session) = trackedDrill(in: ctx)
        let first = try SanCodec.parse("e4", in: session.position)
        await session.submit(first)
        let last = try SanCodec.parse("Nf3", in: session.position)
        await session.submit(last)
        let progress = try XCTUnwrap(line.mastery)
        let finishedAt = progress.lastAttemptedAt

        session.undo()
        await session.submit(last)
        XCTAssertEqual(session.status, .lineComplete)
        XCTAssertEqual(session.correctStreak, 1)
        XCTAssertEqual(progress.correctStreak, 1)
        XCTAssertEqual(progress.timesAttempted, 1)
        XCTAssertEqual(progress.timesCompleted, 1)
        XCTAssertEqual(progress.lastAttemptedAt, finishedAt)
        XCTAssertFalse(progress.isLearned)

        session.reset()
        await session.submit(first)
        await session.submit(last)
        XCTAssertEqual(session.correctStreak, 2)
        XCTAssertEqual(progress.timesCompleted, 2)
        XCTAssertTrue(progress.isLearned)
    }

    func test_undo_to_start_is_practice_until_reset() async throws {
        let ctx = try makeContext()
        let (line, session) = trackedDrill(in: ctx)
        let first = try SanCodec.parse("e4", in: session.position)
        await session.submit(first)
        session.undo()
        await session.submit(first)
        await session.submit(try SanCodec.parse("Nf3", in: session.position))
        XCTAssertEqual(session.status, .lineComplete)
        XCTAssertEqual(session.correctStreak, 0)
        XCTAssertNil(line.mastery)
    }

    func test_resuming_mid_line_or_finishing_a_preview_is_practice() async throws {
        let ctx = try makeContext()
        let (line, session) = trackedDrill(in: ctx)
        session.autoplayNextBookPly(viaShowLine: true)
        session.autoplayNextBookPly(viaShowLine: true)
        let last = try SanCodec.parse("Nf3", in: session.position)
        await session.submit(last)
        XCTAssertEqual(session.correctStreak, 0)
        XCTAssertNil(line.mastery)

        let prefix = [(session.history[0], true), (session.history[1], false)]
        session.restore(history: prefix)
        await session.submit(last)
        XCTAssertEqual(session.status, .lineComplete)
        XCTAssertEqual(session.correctStreak, 0)
        XCTAssertNil(line.mastery)
    }

    func test_black_opener_and_ineffective_undo_still_allow_credit() async throws {
        let ctx = try makeContext()
        let (line, session) = trackedDrill(in: ctx, side: .black)
        session.autoplayNextBookPly()
        session.undo()
        await session.submit(try SanCodec.parse("e5", in: session.position))
        let last = try SanCodec.parse("Nc6", in: session.position)
        await session.submit(last)
        XCTAssertEqual(line.mastery?.correctStreak, 1)
        session.undo()
        await session.submit(last)
        XCTAssertEqual(line.mastery?.timesAttempted, 1)
        XCTAssertEqual(session.correctStreak, 1)
    }

    func test_takeback_cancels_the_scripted_reply_before_a_retry() async throws {
        let ctx = try makeContext()
        let (line, session) = trackedDrill(in: ctx)
        await session.submit(try SanCodec.parse("e4", in: session.position))
        session.scriptedReplyDelayMs = 100
        let last = try SanCodec.parse("Nf3", in: session.position)
        let moved = expectation(description: "player moved before the final reply")
        session.onMoveApplied = { _, _, _, byUser in
            if byUser { moved.fulfill() }
        }
        let pending = Task { await session.submit(last) }
        await fulfillment(of: [moved], timeout: 1)
        session.onMoveApplied = nil
        session.undo()
        await pending.value
        XCTAssertEqual(session.history.count, 2)
        XCTAssertEqual(session.position.sideToMove, .white)
        XCTAssertNil(line.mastery)
    }

    func test_clean_completion_persists_streak_and_attempt_counts() async throws {
        let ctx = try makeContext()
        let plies = [BookPly(san: "e4", uci: "e2e4"), BookPly(san: "e5", uci: "e7e5")]
        let line = makePersistedLine(in: ctx, plies: plies)

        let session = DrillSession(
            line: LineSnapshot(plies: plies),
            oracle: LineBookOracle(plies: plies),
            mode: .strict,
            masteryThreshold: 3
        )
        session.attachProgressTracking(line: line, threshold: 3, context: ctx)

        let e4 = try SanCodec.parse("e4", in: Position.standard)
        await session.submit(e4)

        XCTAssertEqual(session.status, .lineComplete)
        XCTAssertEqual(line.mastery?.correctStreak, 1)
        XCTAssertEqual(line.mastery?.timesAttempted, 1)
        XCTAssertEqual(line.mastery?.timesCompleted, 1)
        XCTAssertEqual(line.mastery?.isLearned, false)
    }

    func test_clean_completions_reach_isLearned_at_threshold() async throws {
        let ctx = try makeContext()
        let plies = [BookPly(san: "e4", uci: "e2e4"), BookPly(san: "e5", uci: "e7e5")]
        let line = makePersistedLine(in: ctx, plies: plies)

        for _ in 0..<3 {
            let session = DrillSession(
                line: LineSnapshot(plies: plies),
                oracle: LineBookOracle(plies: plies),
                mode: .strict,
                masteryThreshold: 3,
                initialStreak: line.mastery?.correctStreak ?? 0
            )
            session.attachProgressTracking(line: line, threshold: 3, context: ctx)
            let e4 = try SanCodec.parse("e4", in: Position.standard)
            await session.submit(e4)
        }

        XCTAssertEqual(line.mastery?.correctStreak, 3)
        XCTAssertEqual(line.mastery?.isLearned, true)
        XCTAssertEqual(line.mastery?.timesAttempted, 3)
        XCTAssertEqual(line.mastery?.timesCompleted, 3)
    }

    func test_mistake_persists_to_mistakes_log() async throws {
        let ctx = try makeContext()
        let plies = [BookPly(san: "e4", uci: "e2e4"), BookPly(san: "e5", uci: "e7e5")]
        let line = makePersistedLine(in: ctx, plies: plies)

        let session = DrillSession(
            line: LineSnapshot(plies: plies),
            oracle: LineBookOracle(plies: plies),
            mode: .strict,
            masteryThreshold: 3
        )
        session.attachProgressTracking(line: line, threshold: 3, context: ctx)

        let d4 = try SanCodec.parse("d4", in: Position.standard)
        await session.submit(d4)

        let recorded = line.mastery?.mistakes ?? []
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.playedSan, "d4")
        XCTAssertEqual(recorded.first?.ply.san, "e4")
    }

    /// New semantics (per user spec): once a line is learned, it stays
    /// learned forever; only the streak resets on a mistake. The
    /// previous behaviour cleared `isLearned` and was confusing — users
    /// felt the app was "forgetting" their progress.
    func test_completion_after_mistake_resets_streak_but_keeps_learned() async throws {
        let ctx = try makeContext()
        let plies = [BookPly(san: "e4", uci: "e2e4"), BookPly(san: "e5", uci: "e7e5")]
        let line = makePersistedLine(in: ctx, plies: plies)
        // pretend the user previously had it learned
        let initial = LineProgress()
        initial.correctStreak = 3
        initial.isLearned = true
        line.mastery = initial

        let session = DrillSession(
            line: LineSnapshot(plies: plies),
            oracle: LineBookOracle(plies: plies),
            mode: .showAndRetry,
            masteryThreshold: 3,
            initialStreak: 3
        )
        session.attachProgressTracking(line: line, threshold: 3, context: ctx)

        // play wrong, then correct, completing the line
        let d4 = try SanCodec.parse("d4", in: Position.standard)
        await session.submit(d4)
        let e4 = try SanCodec.parse("e4", in: Position.standard)
        await session.submit(e4)

        XCTAssertEqual(session.status, .lineComplete)
        XCTAssertEqual(line.mastery?.correctStreak, 0,
                       "a completion that included a mistake must zero the streak")
        XCTAssertEqual(line.mastery?.isLearned, true,
                       "a previously-learned line must stay learned even after a mistake")
    }
}
