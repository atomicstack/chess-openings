import Foundation

/// Loads `punish-corpus.json` from a bundle. Mirrors `SeedLoader`'s
/// `bundle.url(forResource:withExtension:)` pattern — see
/// `Chess Openings/Data/Seed/SeedLoader.swift`.
enum PunishCorpusError: Error {
    case missingBundleResource
}

enum PunishCorpusLoader {
    static func load(bundle: Bundle = .main) throws -> PunishCorpus {
        guard let url = bundle.url(forResource: "punish-corpus", withExtension: "json") else {
            throw PunishCorpusError.missingBundleResource
        }
        return try PunishCorpus(data: try Data(contentsOf: url))
    }
}
