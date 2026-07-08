import XCTest
import ChessKit
@testable import Chess_Openings

/// Shared fixtures for `PunishSession`-based tests. Factored out of
/// `PunishSessionTests` (task 10 brief) so `PunishProgressTests` can build
/// a real session — with a real bootstrap and the sample corpus — without
/// duplicating the exact same setup and risking drift between the two
/// copies.
enum PunishTestFixtures {
    // Italian: 1.e4 e5 2.Nf3 — after 2.Nf3 it's black (opponent) to move; the
    // sample corpus has a blunder (Qf6) at that position. User plays white.
    static func italianLine() -> (LineSnapshot, String) {
        let plies = [
            BookPly(san: "e4", uci: "e2e4"),
            BookPly(san: "e5", uci: "e7e5"),
            BookPly(san: "Nf3", uci: "g1f3"),
            BookPly(san: "Nc6", uci: "b8c6"),   // opponent book at the slot
        ]
        return (LineSnapshot(plies: plies), "italian game|masters|f1c4")
    }

    static func corpus() throws -> PunishCorpus {
        let url = Bundle(for: PunishCorpusTests.self).url(forResource: "punish-corpus-sample", withExtension: "json")!
        return try PunishCorpus(data: try Data(contentsOf: url))
    }

    /// Build and bootstrap a `PunishSession` on the sample Italian line,
    /// ready for `submit(_:)`.
    @MainActor
    static func session(engine: EngineServicing) async throws -> PunishSession {
        let (line, key) = italianLine()
        let s = try XCTUnwrap(PunishSession(line: line, lineStableKey: key, corpus: try corpus(),
                                            band: .beginner, userSide: .white, engine: engine))
        await s.bootstrap()
        return s
    }

    /// Build a ChessKit `Move` from a uci string + a position, mirroring
    /// `EnginePlayoutSession.parseUCI` (see CLAUDE.md's `Square(_:)` gotcha —
    /// the initialiser is non-failable and silently snaps malformed input to
    /// `.a1`, so squares are validated before use).
    static func move(_ uci: String, in position: Position) throws -> Move {
        guard uci.count >= 4,
              isAlgebraicSquare(String(uci.prefix(2))),
              isAlgebraicSquare(String(uci.dropFirst(2).prefix(2)))
        else { throw FixtureError.malformedUCI(uci) }
        let from = Square(String(uci.prefix(2)))
        let to = Square(String(uci.dropFirst(2).prefix(2)))
        guard let piece = position.piece(at: from) else {
            throw FixtureError.noPieceAtStart(uci)
        }
        return Move(result: .move, piece: piece, start: from, end: to)
    }

    private static func isAlgebraicSquare(_ s: String) -> Bool {
        guard s.count == 2 else { return false }
        let file = s.first!
        let rank = s.last!
        return ("a"..."h").contains(file) && ("1"..."8").contains(rank)
    }

    enum FixtureError: Error {
        case malformedUCI(String)
        case noPieceAtStart(String)
    }
}
