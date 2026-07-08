import SwiftUI
import SwiftData
import ChessKit

/// Typed routes for `PunishListView`'s `NavigationStack`. UUID-based
/// so the path is stable across launches (rehydrated SwiftData objects
/// get new in-memory identity; their persistent ids don't) — mirrors
/// `TrainRoute` in `OpeningListView`.
enum PunishRoute: Hashable {
    case drill(openingId: UUID, lineId: UUID)
}

struct PunishListView: View {
    @Environment(\.punishCorpus) private var corpus
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Opening.name)]) private var openings: [Opening]
    @Query private var settingsList: [UserSettings]
    @State private var routes: [PunishRoute] = []

    /// Current band the user is drilling against — drives both the picker
    /// selection and the `hasContent` filtering. Reads through the
    /// singleton `UserSettings` row; falls back to `.intermediate` when
    /// no settings row exists yet (`.task` below inserts one).
    private var band: RatingBand { settingsList.first?.punishRatingBand ?? .intermediate }

    var body: some View {
        NavigationStack(path: $routes) {
            List {
                Section("difficulty") {
                    Picker("rating band", selection: bandBinding()) {
                        ForEach(RatingBand.allCases) { b in
                            Text(b.displayName).tag(b)
                        }
                    }
                }

                if corpus == nil {
                    Section {
                        Text("no punish data")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    sideSection("as white", side: .white)
                    sideSection("as black", side: .black)
                }
            }
            .navigationTitle("punish")
            .navigationDestination(for: PunishRoute.self) { route in
                destinationView(for: route)
            }
        }
        .task { ensureSettingsExist() }
    }

    // MARK: - sections

    /// A section listing every line (across every opening of `side`) that
    /// has punishable content for the current band. Mirrors
    /// `OpeningListView`'s "as white"/"as black" split by `opening.side`.
    @ViewBuilder
    private func sideSection(_ title: LocalizedStringKey, side: Side) -> some View {
        Section(title) {
            ForEach(openings.filter { $0.side == side }) { o in
                ForEach(o.lines.filter { hasContent($0, band: band) }) { line in
                    NavigationLink(value: PunishRoute.drill(openingId: o.id, lineId: line.id)) {
                        row(opening: o, line: line)
                    }
                }
            }
        }
    }

    private func row(opening: Opening, line: Line) -> some View {
        VStack(alignment: .leading) {
            Text(line.name).font(.body)
            Text(opening.name)
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - destination

    @ViewBuilder
    private func destinationView(for route: PunishRoute) -> some View {
        switch route {
        case .drill(let openingId, let lineId):
            if let opening = openings.first(where: { $0.id == openingId }),
               let line = opening.lines.first(where: { $0.id == lineId }) {
                // TODO(Task 12): replace placeholder with PunishDrillView(opening: opening, line: line)
                Text("punish: \(line.name)")
            } else {
                Text("line not found").foregroundStyle(.red)
            }
        }
    }

    // MARK: - content detection

    /// True if `line` has at least one opponent-to-move position with a
    /// `band` blunder in the corpus — i.e. `PunishSession.init?` would
    /// find a slot for it. Walks the line's plies through ChessKit exactly
    /// like `PunishSession`'s slot-detection scan: at each ply, if the
    /// side to move is NOT the user, query the corpus at the pre-move FEN;
    /// then advance with the actual book move (following the promotion
    /// two-step). Returns `false` when the corpus is missing.
    private func hasContent(_ line: Line, band: RatingBand) -> Bool {
        guard let corpus else { return false }
        // `PunishSession` treats `opening.side` as `userSide`; here we
        // reach the owning opening through the line relationship. Default
        // to `.white` if the line is somehow detached.
        let userSide = line.opening?.side ?? .white
        var board = Board(position: .standard)
        for ply in line.plies {
            let preFEN = board.position.fen
            let moverIsUser = board.position.sideToMove == userSide.ckColor
            if !moverIsUser {
                if !corpus.blunders(atRawFEN: preFEN, band: band).isEmpty {
                    return true
                }
            }
            Self.applySan(ply.san, to: &board)
        }
        return false
    }

    /// Apply a SAN move to `board`, following the chesskit promotion
    /// two-step (see CLAUDE.md / `PunishSession.applySan`). No-op if `san`
    /// doesn't parse in the current position.
    private static func applySan(_ san: String, to board: inout Board) {
        guard let move = SANParser.parse(move: san, in: board.position) else { return }
        let pending = board.move(pieceAt: move.start, to: move.end)
        if case .promotion = board.state,
           let pending,
           let promo = move.promotedPiece {
            _ = board.completePromotion(of: pending, to: promo.kind)
        }
    }

    // MARK: - settings

    private func ensureSettingsExist() {
        if settingsList.isEmpty {
            modelContext.insert(UserSettings())
            try? modelContext.save()
        }
    }

    private func current() -> UserSettings { settingsList.first ?? UserSettings() }

    private func bandBinding() -> Binding<RatingBand> {
        Binding(
            get: { self.current().punishRatingBand },
            set: { self.current().punishRatingBand = $0; try? self.modelContext.save() }
        )
    }
}
