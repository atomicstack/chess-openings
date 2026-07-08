import SwiftUI
import SwiftData
import ChessKit

/// The punish drill screen: fast-forwards a book line to a band-
/// appropriate opponent blunder (via `PunishSession`), then grades the
/// user's attempt to punish it against a live engine evaluation.
///
/// Structurally mirrors `DrillView`'s board + session + audio wiring
/// (see CLAUDE.md's "two concurrent session machines") — `PunishSession`
/// is a third, simpler sibling with no scripted-reply/oracle machinery,
/// just `notStarted / waitingForUser / evaluating / solved / showRefutation`.
struct PunishDrillView: View {
    let opening: Opening
    let line: Line

    @Environment(\.punishCorpus) private var corpus
    @Environment(\.modelContext) private var modelContext
    @Query private var settingsList: [UserSettings]

    @State private var session: PunishSession?
    @State private var engine = EngineService()
    @State private var audio: AudioService?
    /// Set once `startSession()` has run (successfully or not), so the
    /// body can tell "still building" apart from "no punishable
    /// content for this band" instead of spinning forever.
    @State private var sessionBuildAttempted = false
    @State private var moveAnnotation: MoveAnnotation?
    /// Whether the user has tapped "show refutation" on the current
    /// `.showRefutation` state. Reset whenever the session leaves that
    /// state (retry, or a fresh solve).
    @State private var revealRefutation = false

    private var settings: UserSettings? { settingsList.first }

    var body: some View {
        VStack(spacing: 12) {
            if let s = session {
                Text(line.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .padding(.horizontal)
                    .frame(maxWidth: .infinity)

                BoardView(
                    position: s.position,
                    orientation: opening.side,
                    highlights: boardHighlights(for: s),
                    bestMoveArrow: refutationArrow(for: s),
                    moveAnnotation: moveAnnotation,
                    moveAnnotationDurationMs: settings?.moveQualityBadgeMs ?? 1500,
                    onMove: { move in
                        Task { await s.submit(move) }
                    },
                    // Move sounds are armed in `onMoveApplied` and played
                    // here, the instant the piece finishes sliding to its
                    // square — exactly like `DrillView`.
                    onMoveAnimationCompleted: { audio?.flushArmed() }
                )
                .padding(.horizontal)
                .layoutPriority(1)

                statusBar(for: s)
                Spacer()
            } else if sessionBuildAttempted {
                emptyState
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(opening.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
            }
        }
        .onChange(of: session?.status) { _, status in
            if status != .showRefutation {
                revealRefutation = false
            }
        }
        .task {
            startSession()
            sessionBuildAttempted = true
            await session?.bootstrap()
        }
        .onDisappear {
            // Each visit to this screen spins up its own `EngineService`
            // (a fresh Stockfish process) — stop it when the user
            // navigates away so repeated punish drills don't leak
            // engine processes. Mirrors `DrillView`'s explicit
            // `engineService?.shutdown()` on playout exit.
            let svc = engine
            Task { await svc.shutdown() }
        }
    }

    // MARK: - empty state

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(emptyStateText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateText: String {
        corpus == nil
            ? "punish data isn't available yet"
            : "nothing to punish here at this rating band"
    }

    // MARK: - status bar

    @ViewBuilder
    private func statusBar(for s: PunishSession) -> some View {
        Group {
            switch s.status {
            case .notStarted:
                row(Text("preparing…").font(.callout).foregroundStyle(.secondary))
            case .waitingForUser:
                row(Text("find the punish").font(.callout).foregroundStyle(.primary))
            case .evaluating:
                row(
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("checking your move…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                )
            case .solved(let quality):
                solvedRow(for: s, quality: quality)
            case .showRefutation:
                refutationRow(for: s)
            }
        }
        .padding(.horizontal)
        .frame(minHeight: 40, alignment: .leading)
    }

    private func row<Content: View>(_ content: Content) -> some View {
        HStack {
            content
            Spacer()
        }
    }

    private func solvedRow(for s: PunishSession, quality: MoveQuality) -> some View {
        HStack(spacing: 6) {
            Text("solved")
                .font(.callout)
                .foregroundStyle(.green)
            Image(systemName: "checkmark")
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.green)
            Spacer()
            Button {
                moveAnnotation = nil
                s.undo()
            } label: {
                Label("undo", systemImage: "arrow.uturn.backward")
            }
            .tint(.orange)
        }
    }

    private func refutationRow(for s: PunishSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("missed it — here's the punish")
                .font(.callout)
                .foregroundStyle(Color(red: 0.85, green: 0.35, blue: 0.25))
            HStack(spacing: 12) {
                Button {
                    revealRefutation.toggle()
                } label: {
                    Label(revealRefutation ? "hide refutation" : "show refutation",
                          systemImage: "eye")
                }
                .tint(.blue)

                Button {
                    revealRefutation = false
                    s.retry()
                } label: {
                    Label("try again", systemImage: "arrow.counterclockwise")
                }
                .tint(.orange)
                Spacer()
            }
            if revealRefutation {
                Text(refutationSAN(for: s))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - session lifecycle

    private func startSession() {
        guard session == nil else { return }
        guard let corpus else { return }
        let snapshot = LineSnapshot(plies: line.plies)
        guard let s = PunishSession(
            line: snapshot,
            lineStableKey: line.stableKey ?? "",
            corpus: corpus,
            band: settings?.punishRatingBand ?? .intermediate,
            userSide: opening.side,
            engine: engine
        ) else {
            return
        }
        let player = AudioService(isEnabled: { [settingsList] in
            settingsList.first?.soundsEnabled ?? true
        })
        s.onMoveApplied = { move, pre, post, byUser in
            let sfx = SoundEffect.forMove(move, pre: pre, post: post, byUser: byUser)
            // Arm, don't play — the board fires the sound when the
            // piece-move animation finishes (see onMoveAnimationCompleted).
            player.arm(sfx)
        }
        s.onSolved = { [weak s] quality in
            guard let last = s?.history.last else { return }
            player.play(.puzzleCorrect)
            moveAnnotation = MoveAnnotation(square: last.end, quality: quality, id: Date())
        }
        s.onFailed = {
            player.play(.incorrect)
        }
        // Wire persistence *after* the audio/badge callbacks so the
        // helper's composition picks them up as the "prior" closures
        // and still fires them once persistence has run — mirrors
        // `DrillView.startSessionIfNeeded`.
        s.attachProgressTracking(context: modelContext)
        audio = player
        session = s
    }

    // MARK: - board dressing

    private func boardHighlights(for s: PunishSession) -> [Square: Set<HighlightKind>] {
        var map: [Square: Set<HighlightKind>] = [:]
        if let last = s.history.last {
            map[last.start, default: []].insert(.lastMove)
            map[last.end, default: []].insert(.lastMove)
        }
        return map
    }

    /// Arrow for the first move of the refutation PV — shown only once
    /// the user has toggled "show refutation" on a missed punish.
    private func refutationArrow(for s: PunishSession) -> BoardView.BestMoveArrow? {
        guard s.status == .showRefutation, revealRefutation,
              let first = s.revealRefutationPV().first,
              let parsed = parseUci(first.uci) else { return nil }
        return BoardView.BestMoveArrow(from: parsed.from, to: parsed.to)
    }

    private func refutationSAN(for s: PunishSession) -> String {
        s.revealRefutationPV().map(\.san).joined(separator: " ")
    }

    private func parseUci(_ uci: String) -> (from: Square, to: Square)? {
        guard uci.count >= 4 else { return nil }
        let fromStr = String(uci.prefix(2))
        let toStr = String(uci.dropFirst(2).prefix(2))
        guard isAlgebraic(fromStr), isAlgebraic(toStr) else { return nil }
        return (Square(fromStr), Square(toStr))
    }

    private func isAlgebraic(_ s: String) -> Bool {
        guard s.count == 2 else { return false }
        let chars = Array(s)
        return ("a"..."h").contains(chars[0]) && ("1"..."8").contains(chars[1])
    }
}
