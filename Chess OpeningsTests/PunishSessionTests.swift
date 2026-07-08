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
