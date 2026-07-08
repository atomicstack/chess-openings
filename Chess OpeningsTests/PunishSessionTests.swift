import XCTest
import ChessKit
@testable import Chess_Openings

@MainActor
final class PunishSessionTests: XCTestCase {
    // Italian: 1.e4 e5 2.Nf3 — after 2.Nf3 it's black (opponent) to move; the
    // sample corpus has a blunder (Qf6) at that position. User plays white.
    private func italianLine() -> (LineSnapshot, String) {
        let plies = [
            BookPly(san: "e4", uci: "e2e4"),
            BookPly(san: "e5", uci: "e7e5"),
            BookPly(san: "Nf3", uci: "g1f3"),
            BookPly(san: "Nc6", uci: "b8c6"),   // opponent book at the slot
        ]
        return (LineSnapshot(plies: plies), "italian game|masters|f1c4")
    }

    private func corpus() throws -> PunishCorpus {
        let url = Bundle(for: PunishCorpusTests.self).url(forResource: "punish-corpus-sample", withExtension: "json")!
        return try PunishCorpus(data: try Data(contentsOf: url))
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
        let (line, key) = italianLine()
        let s = try XCTUnwrap(PunishSession(line: line, lineStableKey: key, corpus: try corpus(),
                                            band: .beginner, userSide: .white, engine: engine))
        await s.bootstrap()
        return s
    }

    func test_winningPunish_isSolved() async throws {
        let fake = FakeEngineService()
        // after the user's move it's black to move; a strongly +white position
        // reads as negative from black's POV. -180 (black POV) -> +180 user POV >= 150.
        fake.scriptedEvaluations = [.cp(-180)]
        let s = try await session(engine: fake)
        let refuting = try makeMove("b1c3", in: s.position)   // Nc3 (matches refutation pv[0])
        await s.submit(refuting)
        if case .solved(let q) = s.status { XCTAssertNotEqual(q, .miss) }
        else { XCTFail("expected solved, got \(s.status)") }
    }

    func test_losingPunish_showsRefutation_andRestoresUserToMove() async throws {
        let fake = FakeEngineService()
        fake.scriptedEvaluations = [.cp(20)]   // black-POV +20 -> user POV -20, not winning
        let s = try await session(engine: fake)
        let weak = try makeMove("a2a3", in: s.position)
        await s.submit(weak)
        XCTAssertEqual(s.status, .showRefutation)
        XCTAssertEqual(s.position.sideToMove, .white)          // back to user to move
        XCTAssertEqual(s.revealRefutationPV().first?.uci, "b1c3")
    }

    /// Build a ChessKit `Move` from a uci string + a position, mirroring
    /// `EnginePlayoutSession.parseUCI` (see CLAUDE.md's `Square(_:)` gotcha —
    /// the initialiser is non-failable and silently snaps malformed input to
    /// `.a1`, so squares are validated before use).
    private func makeMove(_ uci: String, in position: Position) throws -> Move {
        guard uci.count >= 4,
              Self.isAlgebraicSquare(String(uci.prefix(2))),
              Self.isAlgebraicSquare(String(uci.dropFirst(2).prefix(2)))
        else { throw TestMoveError.malformedUCI(uci) }
        let from = Square(String(uci.prefix(2)))
        let to = Square(String(uci.dropFirst(2).prefix(2)))
        guard let piece = position.piece(at: from) else {
            throw TestMoveError.noPieceAtStart(uci)
        }
        return Move(result: .move, piece: piece, start: from, end: to)
    }

    private static func isAlgebraicSquare(_ s: String) -> Bool {
        guard s.count == 2 else { return false }
        let file = s.first!
        let rank = s.last!
        return ("a"..."h").contains(file) && ("1"..."8").contains(rank)
    }

    private enum TestMoveError: Error {
        case malformedUCI(String)
        case noPieceAtStart(String)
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
