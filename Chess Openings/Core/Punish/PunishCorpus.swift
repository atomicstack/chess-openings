import Foundation

// `nonisolated` is REQUIRED: the project builds with SWIFT_DEFAULT_ACTOR_ISOLATION =
// MainActor, so a bare `final class` becomes @MainActor-isolated and gets an
// *isolated deinit*. This read-only corpus is created/read/freed from non-@MainActor
// contexts (XCTest methods, background engine eval), and an off-main isolated-deinit
// hop crashes (swift_task_deinitOnExecutorImpl heap corruption). All stored state is
// immutable + Sendable, so the corpus is safe to share across actors.
nonisolated final class PunishCorpus: Sendable {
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
