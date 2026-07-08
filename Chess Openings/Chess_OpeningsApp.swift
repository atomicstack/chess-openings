import SwiftUI
import SwiftData

private struct PunishCorpusKey: EnvironmentKey {
    static let defaultValue: PunishCorpus? = nil
}

extension EnvironmentValues {
    var punishCorpus: PunishCorpus? {
        get { self[PunishCorpusKey.self] }
        set { self[PunishCorpusKey.self] = newValue }
    }
}

@main
struct Chess_OpeningsApp: App {
    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            Opening.self,
            Line.self,
            LineProgress.self,
            UserSettings.self,
            PersistedPlayoutState.self,
            PunishProgress.self,
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("could not create model container: \(error)")
        }
    }()

    @State private var status = AppStatus()
    // loaded once at launch; nil (rather than crashing) if the bundle
    // resource is somehow missing — punish mode degrades gracefully,
    // matching this app's "seedError" pattern for the openings catalogue.
    private let punishCorpus: PunishCorpus? = try? PunishCorpusLoader.load()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(status)
                .environment(\.punishCorpus, punishCorpus)
        }
        .modelContainer(sharedModelContainer)
    }
}
