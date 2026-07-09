import XCTest
import ChessKit
@testable import Chess_Openings

@MainActor
final class PunishSessionTests: XCTestCase {
    // Italian: 1.e4 e5 2.Nf3 — after 2.Nf3 it's black (opponent) to move; the
    // sample corpus has a blunder (Qf6) at that position. User plays white.
    // Delegates to `PunishTestFixtures` (shared with `PunishProgressTests`
    // — see task 10 brief) so both suites stay in sync on the fixture.
    private func italianLine() -> (LineSnapshot, String) {
        PunishTestFixtures.italianLine()
    }

    private func corpus() throws -> PunishCorpus {
        try PunishTestFixtures.corpus()
    }

    func test_bootstrap_reachesBlunder_userToMove() async throws {
        let (line, key) = italianLine()
        let s = try XCTUnwrap(PunishSession(line: line, lineStableKey: key, corpus: try corpus(),
                                            band: .beginner, userSide: .white,
                                            engine: FakeEngineService()))
        await s.bootstrap()
        XCTAssertEqual(s.status, .waitingForUser)
        // opponent (black) just played the blunder -> white (user) to move
        XCTAssertEqual(s.position.sideToMove, .white)
        // last applied move is the blunder, not the book move
        XCTAssertEqual(s.blunder.move.uci, "d8f6")
        XCTAssertEqual(s.history.last.map { uci(of: $0) }, "d8f6")
    }

    func test_init_returnsNil_whenNoBandBlunderExists() throws {
        let (line, key) = italianLine()
        // expert band has zero blunders at the sample corpus's only slot.
        let s = PunishSession(line: line, lineStableKey: key, corpus: try corpus(),
                               band: .expert, userSide: .white,
                               engine: FakeEngineService())
        XCTAssertNil(s)
    }

    // Regression: a corrupt corpus entry (unparseable blunder SAN) must NOT
    // leave the session claiming it's the user's turn — see CLAUDE.md "Never
    // let the user control the wrong side". `bootstrap()` must fail safe and
    // leave `status == .notStarted` rather than `.waitingForUser`.
    func test_bootstrap_staysNotStarted_whenBlunderSANFailsToApply() async throws {
        let (line, key) = italianLine()
        let corruptCorpus = PunishCorpus(
            version: 1,
            provenance: PunishCorpus.Provenance(stockfish: "Stockfish 18", depth: 20, multipv: 12, sourceSeedVersion: 4),
            positions: [
                // same FEN key the sample fixture uses for "after 1.e4 e5 2.Nf3" (black to move).
                "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq -": PunishCorpus.PositionEntry(
                    opponentSide: "black",
                    bookMove: PunishCorpus.Move(san: "Nc6", uci: "b8c6"),
                    blunders: [
                        PunishCorpus.Blunder(
                            move: PunishCorpus.Move(san: "Zz9", uci: "d8f6"), // unparseable SAN
                            evalDropCp: 101,
                            bands: ["beginner"],
                            refutation: PunishCorpus.Refutation(pv: [], evalAfterCp: 150, mateIn: nil),
                            lines: ["italian game|masters|f1c4"]
                        )
                    ]
                )
            ]
        )
        let s = try XCTUnwrap(PunishSession(line: line, lineStableKey: key, corpus: corruptCorpus,
                                            band: .beginner, userSide: .white,
                                            engine: FakeEngineService()))
        await s.bootstrap()
        // the blunder never applied -> must NOT claim it's the user's turn.
        XCTAssertEqual(s.status, .notStarted)
    }

    func test_bootstrap_firesOnMoveApplied_forLeadUpAndBlunder() async throws {
        let (line, key) = italianLine()
        let s = try XCTUnwrap(PunishSession(line: line, lineStableKey: key, corpus: try corpus(),
                                            band: .beginner, userSide: .white,
                                            engine: FakeEngineService()))
        var appliedByUserFlags: [Bool] = []
        s.onMoveApplied = { _, _, _, byUser in appliedByUserFlags.append(byUser) }
        await s.bootstrap()
        // 3 lead-up plies (e4 user, e5 opponent, Nf3 user) + 1 blunder (opponent)
        XCTAssertEqual(appliedByUserFlags, [true, false, true, false])
        XCTAssertEqual(s.history.count, 4)
        XCTAssertEqual(s.historyByUser, [true, false, true, false])
    }

    // helper: converts a ChessKit Move to its uci string, mirroring
    // StoredMove's from/to/promotion encoding (see StoredMove.swift).
    private func uci(of move: Move) -> String {
        move.start.notation + move.end.notation + (move.promotedPiece.map(promotionLetter) ?? "")
    }

    private func promotionLetter(_ piece: Piece) -> String {
        switch piece.kind {
        case .queen:  return "q"
        case .rook:   return "r"
        case .bishop: return "b"
        case .knight: return "n"
        default:      return ""
        }
    }
}

// MARK: - Task 7: live-graded submit

extension PunishSessionTests {
    private func session(engine: EngineServicing) async throws -> PunishSession {
        try await PunishTestFixtures.session(engine: engine)
    }

    /// Build a session on a corpus whose blunder has an EMPTY `candidates`
    /// array — same position/refutation as the sample fixture's first
    /// blunder, but no cached candidate table — so `submit` is forced onto
    /// the live-eval fallback path. Used to keep fallback coverage now that
    /// the sample fixture's blunder carries real candidates (see
    /// `test_winningPunish_isSolved`).
    private func emptyCandidatesSession(engine: EngineServicing) async throws -> PunishSession {
        let (line, key) = PunishTestFixtures.italianLine()
        let corpus = PunishCorpus(
            version: 2,
            provenance: PunishCorpus.Provenance(stockfish: "Stockfish 18", depth: 20, multipv: 12, sourceSeedVersion: 4),
            positions: [
                "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq -": PunishCorpus.PositionEntry(
                    opponentSide: "black",
                    bookMove: PunishCorpus.Move(san: "Nc6", uci: "b8c6"),
                    blunders: [
                        PunishCorpus.Blunder(
                            move: PunishCorpus.Move(san: "Qf6", uci: "d8f6"),
                            evalDropCp: 101,
                            bands: ["beginner"],
                            refutation: PunishCorpus.Refutation(
                                pv: [PunishCorpus.Move(san: "Nc3", uci: "b1c3")],
                                evalAfterCp: 150, mateIn: nil),
                            lines: ["italian game|masters|f1c4"]
                            // candidates defaults to [] — no cached table.
                        )
                    ]
                )
            ]
        )
        let s = try XCTUnwrap(PunishSession(line: line, lineStableKey: key, corpus: corpus,
                                            band: .beginner, userSide: .white, engine: engine))
        await s.bootstrap()
        return s
    }

    /// A non-refutation winning move with NO cached candidate table takes
    /// the live-eval fallback path — this is the only branch that still
    /// queries the engine and sets `.evaluating`.
    func test_winningPunish_isSolved() async throws {
        let fake = FakeEngineService()
        // after the user's move it's black to move; a strongly +white position
        // reads as negative from black's POV. -180 (black POV) -> +180 user POV >= 150.
        fake.scriptedEvaluations = [.cp(-180)]
        let s = try await emptyCandidatesSession(engine: fake)
        let winning = try makeMove("d2d4", in: s.position)   // not the refutation (b1c3), no cached candidates
        await s.submit(winning)
        if case .solved(let q) = s.status { XCTAssertNotEqual(q, .miss) }
        else { XCTFail("expected solved, got \(s.status)") }
        XCTAssertEqual(fake.evaluateCalls, 1)   // fallback path did query the engine
    }

    /// The cached refutation move is accepted instantly, WITHOUT a live
    /// engine query — this is the latency fast path.
    func test_refutationMove_isSolved_withoutEngineCall() async throws {
        let fake = FakeEngineService()   // no scripted evals — must not be needed
        let s = try await session(engine: fake)
        let refuting = try makeMove("b1c3", in: s.position)   // Nc3 == refutation pv[0]
        await s.submit(refuting)
        if case .solved(let q) = s.status { XCTAssertNotEqual(q, .miss) }
        else { XCTFail("expected solved, got \(s.status)") }
        XCTAssertEqual(fake.evaluateCalls, 0)   // fast path: engine never called
    }

    /// A winning candidate that is NOT the refutation is graded instantly
    /// off the cached table — no engine call. The sample fixture's Qf6
    /// blunder carries `{"san":"Bc4","uci":"f1c4","evalCp":160}` alongside
    /// the refutation.
    func test_candidateWinningMove_isSolved_withoutEngineCall() async throws {
        let fake = FakeEngineService()   // no scripted evals — must not be needed
        let s = try await session(engine: fake)
        let winning = try makeMove("f1c4", in: s.position)   // Bc4, cached evalCp 160 >= threshold
        await s.submit(winning)
        if case .solved(let q) = s.status { XCTAssertNotEqual(q, .miss) }
        else { XCTFail("expected solved, got \(s.status)") }
        XCTAssertEqual(fake.evaluateCalls, 0)   // instant path: engine never called
    }

    /// A legal move that is neither the refutation nor in the cached
    /// candidate table is rejected instantly (never falls through to the
    /// engine) and preserves the "never let the user control the wrong
    /// side" invariant.
    func test_nonCandidateMove_showsRefutation_withoutEngineCall() async throws {
        let fake = FakeEngineService()   // no scripted evals — must not be needed
        let s = try await session(engine: fake)
        let notCached = try makeMove("a2a3", in: s.position)   // legal, not in the candidate table
        await s.submit(notCached)
        XCTAssertEqual(s.status, .showRefutation)
        XCTAssertEqual(fake.evaluateCalls, 0)
        XCTAssertEqual(s.position.sideToMove, .white)   // userSide
    }

    /// A cached candidate below `winThresholdCp` is rejected instantly —
    /// found in the table, but not winning enough. Still no engine call.
    func test_belowThresholdCandidate_showsRefutation_withoutEngineCall() async throws {
        let fake = FakeEngineService()   // no scripted evals — must not be needed
        let s = try await session(engine: fake)
        let notWinningEnough = try makeMove("d2d4", in: s.position)   // cached evalCp 90 < 150
        await s.submit(notWinningEnough)
        XCTAssertEqual(s.status, .showRefutation)
        XCTAssertEqual(fake.evaluateCalls, 0)
    }

    func test_losingPunish_showsRefutation_andRestoresUserToMove() async throws {
        let fake = FakeEngineService()
        let s = try await session(engine: fake)
        let weak = try makeMove("a2a3", in: s.position)   // not cached -> instant reject, no engine needed
        await s.submit(weak)
        XCTAssertEqual(s.status, .showRefutation)
        XCTAssertEqual(s.position.sideToMove, .white)          // back to user to move
        XCTAssertEqual(s.revealRefutationPV().first?.uci, "b1c3")
    }

    /// Build a ChessKit `Move` from a uci string + a position. Delegates to
    /// `PunishTestFixtures.move` (shared with `PunishProgressTests`).
    private func makeMove(_ uci: String, in position: Position) throws -> Move {
        try PunishTestFixtures.move(uci, in: position)
    }
}

// MARK: - Task 8: retry + undo

extension PunishSessionTests {
    // Regression: CLAUDE.md "Never let the user control the wrong side" —
    // retry() must return to the blunder position with the user on the
    // clock, not flip control to the opponent.
    func test_retry_returnsToUserToMove() async throws {
        let fake = FakeEngineService()
        fake.scriptedEvaluations = [.cp(20)]   // not winning -> showRefutation
        let s = try await session(engine: fake)
        await s.submit(try makeMove("a2a3", in: s.position))
        XCTAssertEqual(s.status, .showRefutation)
        s.retry()
        XCTAssertEqual(s.status, .waitingForUser)
        XCTAssertEqual(s.position.sideToMove, .white)   // userSide
    }

    func test_retry_isNoop_whenNotShowingRefutation() async throws {
        let fake = FakeEngineService()
        let s = try await session(engine: fake)
        XCTAssertEqual(s.status, .waitingForUser)
        s.retry()
        XCTAssertEqual(s.status, .waitingForUser)
    }

    // Regression: CLAUDE.md "Never let the user control the wrong side" —
    // undo() must pop exactly the user's punishing move and land back on
    // the blunder position with the user (never the opponent) to move.
    func test_undo_afterSolve_landsOnUserToMove() async throws {
        let fake = FakeEngineService()
        fake.scriptedEvaluations = [.cp(-180)]   // winning -> solved
        let s = try await session(engine: fake)
        await s.submit(try makeMove("b1c3", in: s.position))
        guard case .solved = s.status else { return XCTFail("expected solved, got \(s.status)") }
        s.undo()
        XCTAssertEqual(s.status, .waitingForUser)
        XCTAssertEqual(s.position.sideToMove, .white)   // MUST be userSide, never opponent
        XCTAssertEqual(s.history.count, 4)              // just the lead-up + blunder remain
        XCTAssertEqual(s.historyByUser, [true, false, true, false])
    }

    func test_undo_isNoop_whenNotSolved() async throws {
        let fake = FakeEngineService()
        let s = try await session(engine: fake)
        XCTAssertEqual(s.status, .waitingForUser)
        let historyCountBefore = s.history.count
        s.undo()
        XCTAssertEqual(s.status, .waitingForUser)
        XCTAssertEqual(s.history.count, historyCountBefore)
    }
}

// MARK: - Task 7 minor: cp() mate scaling

extension PunishSessionTests {
    func test_cp_scalesMateScoresOntoCpScale() {
        // n >= 0 (mate for the side to move) -> mateScale - n.
        XCTAssertEqual(PunishSession.cp(.mate(in: 3)), 99_997)
        // n < 0 (mate against the side to move) -> -mateScale - n.
        XCTAssertEqual(PunishSession.cp(.mate(in: -2)), -99_998)
        // plain cp scores pass through unchanged.
        XCTAssertEqual(PunishSession.cp(.cp(42)), 42)
    }
}
