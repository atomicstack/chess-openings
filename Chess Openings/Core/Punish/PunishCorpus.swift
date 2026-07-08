import Foundation

// `nonisolated` is REQUIRED: the project builds with SWIFT_DEFAULT_ACTOR_ISOLATION =
// MainActor, so a bare `final class` becomes @MainActor-isolated and gets an
// *isolated deinit*. This read-only corpus is created/read/freed from non-@MainActor
// contexts (XCTest methods, background engine eval), and an off-main isolated-deinit
// hop crashes (swift_task_deinitOnExecutorImpl heap corruption). All stored state is
// immutable + Sendable, so the corpus is safe to share across actors.
nonisolated final class PunishCorpus: Sendable {
    // All nested types are explicitly Sendable so the `Sendable` conformance on
    // the class is robust (immutable value types; explicit conformance survives a
    // future `public` modifier, which would otherwise drop implicit synthesis).
    struct Move: Codable, Hashable, Sendable { let san: String; let uci: String }
    struct Refutation: Codable, Sendable { let pv: [Move]; let evalAfterCp: Int; let mateIn: Int? }
    struct Blunder: Codable, Sendable {
        let move: Move
        let evalDropCp: Int
        let bands: [String]
        let refutation: Refutation
        let lines: [String]
        // `plausibility` is present in the JSON but unused at runtime; omitting
        // it from the struct makes JSONDecoder ignore it.
    }
    struct PositionEntry: Codable, Sendable {
        let opponentSide: String
        let bookMove: Move
        let blunders: [Blunder]
    }
    // Decodes only the runtime-relevant provenance fields; extra keys in the
    // JSON (maiaNets, lichessBuckets) are intentionally ignored (YAGNI).
    struct Provenance: Codable, Sendable {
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

nonisolated extension PunishCorpus {
    /// Drops the halfmove-clock + fullmove-number fields (the corpus key form).
    static func normalizeFEN(_ fen: String) -> String {
        let f = fen.split(separator: " ")
        guard f.count >= 4 else { return fen }
        return f.prefix(4).joined(separator: " ")
    }

    func entry(forRawFEN fen: String) -> PositionEntry? {
        positions[Self.normalizeFEN(fen)]
    }

    func blunders(atRawFEN fen: String, band: RatingBand) -> [Blunder] {
        guard let e = entry(forRawFEN: fen) else { return [] }
        return e.blunders.filter { $0.bands.contains(band.rawValue) }
    }
}
