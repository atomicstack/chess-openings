import XCTest
import ChessKit
@testable import Chess_Openings

final class PunishCorpusTests: XCTestCase {
    private func sampleData() throws -> Data {
        let url = Bundle(for: Self.self).url(forResource: "punish-corpus-sample", withExtension: "json")!
        return try Data(contentsOf: url)
    }

    func test_decodesSchema() throws {
        let c = try PunishCorpus(data: sampleData())
        XCTAssertEqual(c.version, 2)
        XCTAssertEqual(c.provenance.stockfish, "Stockfish 18")
        XCTAssertEqual(c.positions.count, 1)
        let pos = try XCTUnwrap(c.positions["rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq -"])
        XCTAssertEqual(pos.opponentSide, "black")
        XCTAssertEqual(pos.bookMove.uci, "b8c6")
        XCTAssertEqual(pos.blunders.count, 2)
    }

    func test_mateInIsOptional_andArraysNonNil() throws {
        let c = try PunishCorpus(data: sampleData())
        let bl = c.positions.values.first!.blunders[0]
        XCTAssertNil(bl.refutation.mateIn)          // null -> nil
        XCTAssertEqual(bl.refutation.pv.count, 2)   // [] would be empty, never nil
        XCTAssertEqual(bl.bands, ["beginner","intermediate"])
    }
}

// MARK: - v2 schema: candidates (lenient decode)

extension PunishCorpusTests {
    // v2 corpus: the fixture's first blunder carries a `candidates` array.
    // `candidates[0]` must match the refutation's first move exactly (the
    // frozen schema invariant the Go writer guarantees).
    func test_candidates_decodeWhenPresent() throws {
        let c = try PunishCorpus(data: sampleData())
        let bl = c.positions.values.first!.blunders[0]
        XCTAssertEqual(bl.candidates.count, 3)
        XCTAssertEqual(bl.candidates.first?.uci, bl.refutation.pv.first?.uci)
        XCTAssertEqual(bl.candidates.first?.evalCp, bl.refutation.evalAfterCp)
        XCTAssertEqual(bl.candidates.first?.mateIn, bl.refutation.mateIn)
    }

    // Forward/backward safety: a blunder with no `candidates` key at all
    // (the fixture's second blunder, and every blunder in the v1 corpus)
    // must decode to `[]` rather than failing the whole decode.
    func test_candidates_defaultsToEmptyArray_whenKeyMissing() throws {
        let c = try PunishCorpus(data: sampleData())
        let bl = c.positions.values.first!.blunders[1]
        XCTAssertTrue(bl.candidates.isEmpty)
    }

    // The v1 fixture-shaped corpus (no `candidates` key anywhere, `version: 1`)
    // must still decode cleanly end to end.
    func test_v1CorpusWithoutCandidatesKey_stillDecodes() throws {
        let v1JSON = """
        { "version": 1,
          "provenance": { "stockfish": "Stockfish 18", "depth": 20, "multipv": 12, "sourceSeedVersion": 4 },
          "positions": {
            "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq -": {
              "opponentSide": "black",
              "bookMove": { "san": "Nc6", "uci": "b8c6" },
              "blunders": [
                { "move": { "san": "Qf6", "uci": "d8f6" }, "evalDropCp": 101,
                  "bands": ["beginner"],
                  "refutation": { "pv": [ { "san": "Nc3", "uci": "b1c3" } ], "evalAfterCp": 150, "mateIn": null },
                  "lines": ["italian game|masters|f1c4"] }
              ]
            }
          }
        }
        """
        let c = try PunishCorpus(data: Data(v1JSON.utf8))
        XCTAssertEqual(c.version, 1)
        let bl = c.positions.values.first!.blunders[0]
        XCTAssertTrue(bl.candidates.isEmpty)
    }
}

extension PunishCorpusTests {
    func test_normalizeFEN_stripsCounters() {
        let full = "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 1 3"
        XCTAssertEqual(PunishCorpus.normalizeFEN(full),
                       "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq -")
    }
    func test_lookupNormalizesRawFEN() throws {
        let c = try PunishCorpus(data: sampleData())
        // full 6-field fen (as ChessKit would produce) must still resolve
        let raw = "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 1 3"
        XCTAssertNotNil(c.entry(forRawFEN: raw))
    }
    func test_bandFilter() throws {
        let c = try PunishCorpus(data: sampleData())
        let raw = "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 1 3"
        XCTAssertEqual(c.blunders(atRawFEN: raw, band: .beginner).count, 2)      // both tagged beginner
        XCTAssertEqual(c.blunders(atRawFEN: raw, band: .intermediate).count, 1)  // only Qf6
        XCTAssertEqual(c.blunders(atRawFEN: raw, band: .expert).count, 0)        // none
    }
}

// MARK: - Task 9: bundled real corpus load

extension PunishCorpusTests {
    // the app target ships the real generated corpus at bundle root
    // (Chess Openings/Resources/punish-corpus.json), same as openings.json.
    //
    // NOTE: the task brief's suggested `Bundle(for: SeedLoader.self)` does
    // not compile — `SeedLoader` is a `struct`, and `Bundle.init(for:)`
    // requires `AnyClass`. `Bundle.main` resolves the same app bundle here
    // because "Chess OpeningsTests" is a hosted unit test target
    // (TEST_HOST / BUNDLE_LOADER point at the app binary — see
    // project.pbxproj), same mechanism `SeedIntegrityTests` relies on via
    // its `Bundle(for: Self.self) ?? Bundle.main` fallback.
    func test_loadsBundledResource() throws {
        let c = try PunishCorpusLoader.load(bundle: Bundle.main)
        XCTAssertGreaterThan(c.positions.count, 0)
        XCTAssertEqual(c.version, 2)
        for (fen, entry) in c.positions {
            let pre = try XCTUnwrap(Position(fen: fen + " 0 1"))
            XCTAssertFalse(entry.blunders.isEmpty)
            for blunder in entry.blunders {
                var board = Board(position: pre)
                try XCTUnwrap(Self.applySanForTest(blunder.move.san, to: &board), fen)
                let best = try XCTUnwrap(blunder.candidates.first, fen)
                let reply = try XCTUnwrap(blunder.refutation.pv.first)
                XCTAssertEqual(best.uci, reply.uci, fen)
                XCTAssertEqual(best.san, reply.san, fen)
                XCTAssertEqual(best.evalCp, blunder.refutation.evalAfterCp, fen)
                XCTAssertEqual(best.mateIn, blunder.refutation.mateIn, fen)
                XCTAssertTrue(best.evalCp >= 250 || (best.mateIn ?? 0) > 0, fen)
                for candidate in blunder.candidates {
                    let move = try XCTUnwrap(SANParser.parse(move: candidate.san, in: board.position),
                                             "\(fen) \(blunder.move.san) \(candidate.san)")
                    XCTAssertTrue(board.canMove(pieceAt: move.start, to: move.end), candidate.san)
                }
            }
        }
    }
}

// MARK: - Task 9: CRITICAL — FEN-key compatibility between the offline
// corpus generator (Go / corentings/chess) and ChessKit's own FEN output.
//
// The corpus keys are the first 4 FEN fields, normalized offline. This
// test proves ChessKit-generated FENs (including castling and en-passant
// notation) actually resolve against those keys when walking the real
// seed lines — if they don't match, every punish list would be empty
// despite a fully populated corpus.
extension PunishCorpusTests {
    func test_realCorpusKeys_resolveAgainstChessKitGeneratedSeedFENs() throws {
        let corpusURL = try XCTUnwrap(
            Bundle.main.url(forResource: "punish-corpus", withExtension: "json")
        )
        let corpus = try PunishCorpus(data: try Data(contentsOf: corpusURL))

        let openingsURL = try XCTUnwrap(
            Bundle.main.url(forResource: "openings", withExtension: "json")
        )
        let dto = try JSONDecoder().decode(SeedDTO.self, from: try Data(contentsOf: openingsURL))

        var resolvedCount = 0
        var totalPlies = 0
        // A few example mismatches (if any) for diagnosis, capped so
        // failure output stays readable.
        var mismatchExamples: [(fen: String, nearestKeys: [String])] = []

        for opening in dto.openings {
            for line in opening.lines {
                var board = Board(position: .standard)
                for ply in line.plies {
                    totalPlies += 1
                    let preFEN = board.position.fen
                    if corpus.entry(forRawFEN: preFEN) != nil {
                        resolvedCount += 1
                    } else if mismatchExamples.count < 5 {
                        let normalized = PunishCorpus.normalizeFEN(preFEN)
                        // cheapest possible "nearest" diagnostic: same board
                        // field (before the first space) as a corpus key.
                        let boardField = normalized.split(separator: " ").first.map(String.init) ?? normalized
                        let nearest = corpus.positions.keys
                            .filter { $0.hasPrefix(boardField) }
                            .prefix(3)
                        mismatchExamples.append((fen: normalized, nearestKeys: Array(nearest)))
                    }

                    guard let move = Self.applySanForTest(ply.san, to: &board) else {
                        XCTFail("\(opening.name)/\(line.name): illegal san '\(ply.san)'")
                        break
                    }
                    _ = move
                }
            }
        }

        if resolvedCount == 0 {
            var diagnosis = "corpus FEN keys do not match ChessKit-generated FENs " +
                "(likely en-passant or castling notation mismatch).\n"
            diagnosis += "walked \(totalPlies) seed plies, 0 resolved against \(corpus.positions.count) corpus keys.\n"
            for example in mismatchExamples {
                diagnosis += "  chesskit normalized FEN: \(example.fen)\n"
                diagnosis += "    nearest corpus keys (same board field): \(example.nearestKeys)\n"
            }
            XCTFail(diagnosis)
            return
        }

        XCTAssertGreaterThan(resolvedCount, 0,
                              "expected at least some seed positions to resolve against the real corpus")
    }

    /// Mirror of `PunishSession.applySan` — SAN parse + chesskit's required
    /// promotion two-step (CLAUDE.md "Promotion: two-step or you'll ship
    /// the bug a third time"). Duplicated here per the task brief rather
    /// than exposing `PunishSession`'s private helper to tests.
    @discardableResult
    private static func applySanForTest(_ san: String, to board: inout Board) -> Move? {
        guard let move = SANParser.parse(move: san, in: board.position) else { return nil }
        guard let pending = board.move(pieceAt: move.start, to: move.end) else { return nil }
        var committed = pending
        if case .promotion = board.state,
           let promo = move.promotedPiece {
            committed = board.completePromotion(of: pending, to: promo.kind)
        }
        return committed
    }
}
