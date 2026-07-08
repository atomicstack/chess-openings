import Foundation

final class PunishCorpus {
    struct Move: Codable, Hashable { let san: String; let uci: String }
    struct Refutation: Codable { let pv: [Move]; let evalAfterCp: Int; let mateIn: Int? }
    struct Blunder: Codable {
        let move: Move
        let evalDropCp: Int
        let bands: [String]
        let refutation: Refutation
        let lines: [String]
        // `plausibility` is present in the JSON but unused at runtime; omitting
        // it from the struct makes JSONDecoder ignore it.
    }
    struct PositionEntry: Codable {
        let opponentSide: String
        let bookMove: Move
        let blunders: [Blunder]
    }
    struct Provenance: Codable {
        let stockfish: String
        let depth: Int
        let multipv: Int
        let sourceSeedVersion: Int
    }
    private struct DTO: Codable {
        let version: Int
        let provenance: Provenance
        let positions: [String: PositionEntry]
    }

    let version: Int
    let provenance: Provenance
    let positions: [String: PositionEntry]

    init(version: Int, provenance: Provenance, positions: [String: PositionEntry]) {
        self.version = version; self.provenance = provenance; self.positions = positions
    }

    convenience init(data: Data) throws {
        let dto = try JSONDecoder().decode(DTO.self, from: data)
        self.init(version: dto.version, provenance: dto.provenance, positions: dto.positions)
    }
}
