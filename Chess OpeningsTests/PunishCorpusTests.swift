import XCTest
@testable import Chess_Openings

final class PunishCorpusTests: XCTestCase {
    private func sampleData() throws -> Data {
        let url = Bundle(for: Self.self).url(forResource: "punish-corpus-sample", withExtension: "json")!
        return try Data(contentsOf: url)
    }

    func test_decodesSchema() throws {
        let c = try PunishCorpus(data: sampleData())
        XCTAssertEqual(c.version, 1)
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
