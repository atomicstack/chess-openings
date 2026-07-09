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
    /// A candidate reply at the post-blunder position (v2 corpus). `san` is
    /// parseable in the user's to-move position; `evalCp`/`mateIn` follow the
    /// same user-pov convention as `Refutation.evalAfterCp`/`mateIn`.
    /// `candidates[0]` is always the refutation's first move (same uci/eval).
    struct Candidate: Codable, Sendable { let san: String; let uci: String; let evalCp: Int; let mateIn: Int? }
    struct Blunder: Codable, Sendable {
        let move: Move
        let evalDropCp: Int
        let bands: [String]
        let refutation: Refutation
        let lines: [String]
        // v2 corpus field: top-N candidate replies + evals, ordered best-first,
        // always present (`[]` if none). Decoded LENIENTLY via a custom
        // `init(from:)` below so a v1 corpus (no `candidates` key at all)
        // still decodes cleanly instead of failing — see CLAUDE.md-adjacent
        // brief note: this type must tolerate both schema versions.
        let candidates: [Candidate]
        // `plausibility` is present in the JSON but unused at runtime; omitting
        // it from the struct makes JSONDecoder ignore it.

        private enum CodingKeys: String, CodingKey {
            case move, evalDropCp, bands, refutation, lines, candidates
        }

        init(move: Move, evalDropCp: Int, bands: [String], refutation: Refutation,
             lines: [String], candidates: [Candidate] = []) {
            self.move = move
            self.evalDropCp = evalDropCp
            self.bands = bands
            self.refutation = refutation
            self.lines = lines
            self.candidates = candidates
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            move = try c.decode(Move.self, forKey: .move)
            evalDropCp = try c.decode(Int.self, forKey: .evalDropCp)
            bands = try c.decode([String].self, forKey: .bands)
            refutation = try c.decode(Refutation.self, forKey: .refutation)
            lines = try c.decode([String].self, forKey: .lines)
            // Missing key (v1 corpus) -> [], not a decode failure.
            candidates = try c.decodeIfPresent([Candidate].self, forKey: .candidates) ?? []
        }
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
