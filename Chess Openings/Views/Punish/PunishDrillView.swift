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
///
/// Controls mirror `DrillView.controlsRow`: a persistent four-button bar
/// (hint / solution / undo / retry) with the same tints and icons, so
/// punish feels like the rest of the app. The "answer" the hint pulses
/// and the solution arrows is the refutation's first move.
struct PunishDrillView: View {
    let opening: Opening
    let line: Line

    @Environment(\.punishCorpus) private var corpus
    @Environment(\.modelContext) private var modelContext
    @Query private var settingsList: [UserSettings]
    @Query private var persistedPlayouts: [PersistedPlayoutState]

    @State private var session: PunishSession?
    @State private var engine = EngineService()
    @State private var audio: AudioService?
    /// Set once `startSession()` has run (successfully or not), so the
    /// body can tell "still building" apart from "no punishable
    /// content for this band" instead of spinning forever.
    @State private var sessionBuildAttempted = false
    @State private var moveAnnotation: MoveAnnotation?
    /// Hint pulses the refutation's source square (partial help).
    /// Solution draws the refutation arrow (full move). Mutually
    /// exclusive, exactly like `DrillView`. Both reset whenever the
    /// session's status changes (a move invalidates them).
    @State private var hintShown = false
    @State private var solutionShown = false
    @State private var showSettingsSheet = false
    /// The live "play vs engine" tear-off, mirroring `DrillView`'s
    /// playout sub-mode. `nil` until the user taps "play vs engine";
    /// reused `engine` above drives it — no second `EngineService`.
    @State private var playout: EnginePlayoutSession?
    @State private var playoutHint: EngineMove?
    /// FEN the active playout tore off from — mirrors
    /// `DrillView.playoutStartingFEN`. Needed to rebuild the session on
    /// resume and to persist as `PersistedPlayoutState.startingFEN`.
    @State private var playoutStartingFEN: String?
    /// Which match-management action is awaiting user confirmation.
    /// `nil` when no modal is up.
    @State private var pendingConfirmation: PlayoutConfirmation?

    /// Approximate height in points of a single control row — used to
    /// pad the bottom of the puzzle controls block so the layout keeps
    /// the same rhythm whether the puzzle row or the playout row is
    /// showing. Mirrors `DrillView.controlsRowHeight`.
    private let controlsRowHeight: CGFloat = 60

    /// Mirrors `DrillView.PlayoutConfirmation` exactly — see that type
    /// for rationale. Duplicated here rather than shared because the
    /// two views are otherwise independent tear-offs.
    enum PlayoutConfirmation: Identifiable {
        case draw, resign, exit

        var id: Self { self }

        var title: String {
            switch self {
            case .draw:   return "offer a draw?"
            case .resign: return "resign the game?"
            case .exit:   return "exit playout?"
            }
        }

        var message: String {
            switch self {
            case .draw:   return "stockfish will accept if the position is roughly equal, otherwise the game continues."
            case .resign: return "stockfish takes the win immediately and this game ends."
            case .exit:   return "your current game will end."
            }
        }

        var confirmLabel: String {
            switch self {
            case .draw:   return "offer"
            case .resign: return "resign"
            case .exit:   return "exit"
            }
        }

        var confirmRole: ButtonRole? {
            switch self {
            case .draw:   return nil
            case .resign: return .destructive
            case .exit:   return .destructive
            }
        }
    }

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
                    position: playout?.position ?? s.position,
                    orientation: opening.side,
                    highlights: boardHighlights(for: s),
                    bestMoveArrow: solutionArrow(for: s),
                    moveAnnotation: moveAnnotation,
                    moveAnnotationDurationMs: settings?.moveQualityBadgeMs ?? 1500,
                    onMove: { move in
                        if let p = playout {
                            Task { await p.submit(move) }
                        } else {
                            Task { await s.submit(move) }
                        }
                    },
                    // Move sounds are armed in `onMoveApplied` and played
                    // here, the instant the piece finishes sliding to its
                    // square — exactly like `DrillView`.
                    onMoveAnimationCompleted: { audio?.flushArmed() }
                )
                .padding(.horizontal)
                .layoutPriority(1)

                if let p = playout {
                    PlayoutPromptRow(
                        session: p,
                        onAcceptEngineResign: { p.acceptEngineResignation() },
                        onDeclineEngineResign: { p.declineEngineResignation() }
                    )
                    // NOTE: DrillView also renders a combined move-list
                    // row here (drill trail + playout continuation).
                    // Omitted in this pass — punish has no equivalent
                    // book trail to prefix, and the move list is polish
                    // rather than core parity. Revisit if requested.
                    Spacer()
                    PlayoutControlsRow(
                        session: p,
                        hintShown: $hintShown,
                        solutionShown: $solutionShown,
                        onResign: { withAnimation(.easeOut(duration: 0.18)) { pendingConfirmation = .resign } },
                        onOfferDraw: { withAnimation(.easeOut(duration: 0.18)) { pendingConfirmation = .draw } },
                        onExitPlayout: { withAnimation(.easeOut(duration: 0.18)) { pendingConfirmation = .exit } }
                    )
                    // Lift the control group up by one row-height —
                    // puzzle mode fills the same slot with playVsEngineRow.
                    Color.clear.frame(height: controlsRowHeight)
                    Spacer()
                } else {
                    statusBar(for: s)
                    controlsRow(for: s)
                    playVsEngineRow(for: s)
                    Spacer()
                }
            } else if sessionBuildAttempted {
                emptyState
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            BrainThinkingIndicator(
                isThinking: playout?.status == .engineThinking
            )
        }
        .overlay {
            if let confirmation = pendingConfirmation {
                ConfirmationModal(
                    title: confirmation.title,
                    message: confirmation.message,
                    confirmLabel: confirmation.confirmLabel,
                    confirmRole: confirmation.confirmRole,
                    onConfirm: {
                        executePendingConfirmation(confirmation)
                        withAnimation(.easeIn(duration: 0.14)) {
                            pendingConfirmation = nil
                        }
                    },
                    onCancel: {
                        withAnimation(.easeIn(duration: 0.14)) {
                            pendingConfirmation = nil
                        }
                    }
                )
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
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettingsSheet = true } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("settings")
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView()
        }
        .onChange(of: session?.status) { _, _ in
            // Any status change (a submitted move, a retry, an undo)
            // invalidates whatever hint/solution the user had visible —
            // mirrors `DrillView` clearing hint/solution on every move.
            hintShown = false
            solutionShown = false
        }
        .onChange(of: playout?.history.count ?? 0) { _, _ in
            // Mirror DrillView: a new playout move invalidates whatever
            // hint/solution was visible. User must re-enable to see the
            // hint for the next position.
            hintShown = false
            solutionShown = false
            refreshPlayoutHintIfNeeded()
            // Persist the current punish-playout snapshot so a relaunch
            // can resume from this ply — mirrors DrillView's
            // snapshotPlayoutState call in the same onChange.
            snapshotPunishPlayout()
        }
        .onChange(of: playoutGameIsOver) { _, isOver in
            // The game ended (mate, resign, draw, etc.) — wipe the
            // snapshot so the next launch doesn't try to resume into a
            // finished game. Mirrors DrillView's equivalent handler.
            if isOver { clearPersistedPunishPlayout() }
        }
        .onChange(of: hintShown) { _, _ in
            refreshPlayoutHintIfNeeded()
        }
        .onChange(of: solutionShown) { _, _ in
            refreshPlayoutHintIfNeeded()
        }
        .task {
            startSession()
            sessionBuildAttempted = true
            await session?.bootstrap()
            // Auto-resume a punish-mode playout left mid-game on this
            // line. Scoped to `.punishPlayout` only — never picks up a
            // drill/playout row for the same line (see
            // PersistedPlayoutState.match).
            if let saved = PersistedPlayoutState.match(
                in: persistedPlayouts, openingId: opening.id, lineId: line.id,
                phases: [.punishPlayout]
            ) {
                restorePunishPlayout(from: saved)
            }
            // Warm the engine (NNUE load) in the background so the first
            // graded move that DOES need a live eval — an off-book reply
            // that isn't the cached refutation — doesn't pay cold-start
            // latency on top of the search. The refutation itself is
            // graded instantly from the corpus with no engine call.
            if let pos = session?.position {
                Task { _ = await engine.evaluate(at: pos, budget: .depth(1)) }
            }
        }
        .onDisappear {
            // Each visit to this screen spins up its own `EngineService`
            // (a fresh Stockfish process) — stop it when the user
            // navigates away so repeated punish drills don't leak
            // engine processes. Mirrors `DrillView`'s explicit
            // `engineService?.shutdown()` on playout exit. Shared by
            // both the puzzle and the playout tear-off, so a single
            // shutdown covers whichever is active.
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

    // MARK: - status bar (messaging only — actions live in controlsRow)

    @ViewBuilder
    private func statusBar(for s: PunishSession) -> some View {
        Group {
            switch s.status {
            case .notStarted:
                message("preparing…", color: .secondary)
            case .waitingForUser:
                message("find the punish", color: .primary)
            case .evaluating:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("checking your move…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            case .solved:
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("solved")
                        .font(.callout)
                        .foregroundStyle(.green)
                    Spacer()
                }
            case .showRefutation:
                VStack(alignment: .leading, spacing: 2) {
                    Text("missed it — here's the punish")
                        .font(.callout)
                        .foregroundStyle(Color(red: 0.85, green: 0.35, blue: 0.25))
                    Text(numberedRefutation(for: s))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        // Wrap at the screen edge and grow vertically
                        // instead of truncating to one line.
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal)
        .frame(minHeight: 40, alignment: .leading)
    }

    private func message(_ text: String, color: Color) -> some View {
        HStack {
            Text(text).font(.callout).foregroundStyle(color)
            Spacer()
        }
    }

    // MARK: - controls row (mirrors DrillView.controlsRow)

    private func controlsRow(for s: PunishSession) -> some View {
        HStack(spacing: 0) {
            // Hint: pulse the refutation's source square.
            Button {
                hintShown.toggle()
                if hintShown { solutionShown = false }
            } label: {
                Label(hintShown ? "hide hint" : "hint", systemImage: "lightbulb")
            }
            .tint(.green)
            .disabled(!canHint(s))
            .frame(maxWidth: .infinity)

            // Solution: arrow the full refutation move.
            Button {
                solutionShown.toggle()
                if solutionShown { hintShown = false }
            } label: {
                Label(solutionShown ? "hide" : "solution", systemImage: "eye")
            }
            .tint(.blue)
            .disabled(!canSolution(s))
            .frame(maxWidth: .infinity)

            // Undo: take back a solved punish and try a different move.
            Button {
                moveAnnotation = nil
                s.undo()
            } label: {
                Label("undo", systemImage: "arrow.uturn.backward")
            }
            .tint(.orange)
            .disabled(!canUndo(s))
            .frame(maxWidth: .infinity)

            // Retry: after a miss, return to the blunder and try again.
            Button {
                moveAnnotation = nil
                s.retry()
            } label: {
                Label("retry", systemImage: "arrow.clockwise")
            }
            .tint(.red)
            .disabled(!canRetry(s))
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal)
    }

    private func canHint(_ s: PunishSession) -> Bool {
        s.status == .waitingForUser
    }

    private func canSolution(_ s: PunishSession) -> Bool {
        s.status == .waitingForUser || s.status == .showRefutation
    }

    private func canUndo(_ s: PunishSession) -> Bool {
        if case .solved = s.status { return true }
        return false
    }

    private func canRetry(_ s: PunishSession) -> Bool {
        s.status == .showRefutation
    }

    // MARK: - play vs engine row (mirrors DrillView.showLineRow, minus
    // "show line" — punish has no book line to preview)

    private func playVsEngineRow(for s: PunishSession) -> some View {
        HStack {
            Spacer()
            Button {
                startPlayout(from: s)
            } label: {
                Label("play vs engine", systemImage: "cpu")
            }
            .tint(.blue)
            .disabled(!canStartPlayout(s))
            Spacer()
        }
        .padding(.horizontal)
        .frame(height: controlsRowHeight)
    }

    /// "play vs engine" is only enabled once the punish position is
    /// settled and interactive — either the user hasn't moved yet
    /// (`.waitingForUser`) or already solved the punish (`.solved`).
    /// Disabled mid-grade (`.evaluating`), before bootstrap
    /// (`.notStarted`), and while the refutation is being shown
    /// (`.showRefutation`) — the user should retry the puzzle first.
    private func canStartPlayout(_ s: PunishSession) -> Bool {
        if s.status == .waitingForUser { return true }
        if case .solved = s.status { return true }
        return false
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

    // MARK: - play vs engine tear-off (mirrors DrillView's playout)

    /// Tear-off entry to the engine playout, starting from the punish
    /// session's CURRENT position — the blunder position if the user
    /// hasn't attempted it yet (`.waitingForUser`), or the post-punish
    /// position if they already solved it (`.solved`). Reuses the
    /// punish view's own `engine` — no second `EngineService`.
    private func startPlayout(from s: PunishSession) {
        let level = EngineLevel(rawSkill: settings?.engineLevel ?? 10)
        let newPlayout = EnginePlayoutSession(
            startingPosition: s.position,
            userSide: opening.side,
            level: level,
            engine: engine
        )
        wirePlayoutCallbacks(on: newPlayout)
        moveAnnotation = nil
        playoutStartingFEN = s.position.fen
        playout = newPlayout
        snapshotPunishPlayout()
        Task { await newPlayout.bootstrap() }
    }

    /// Shared playout callback wiring, mirrors `DrillView.wirePlayoutCallbacks`:
    /// arm move sounds through the existing `audio` player, and run the
    /// same move-quality analysis DrillView does so the badge appears
    /// during playout. Simplified relative to DrillView's version —
    /// no `precomputeTask` caching, since punish only spins up one
    /// playout at a time from a settled position rather than racing a
    /// background bestmove search while the user is still deciding.
    private func wirePlayoutCallbacks(on playoutSession: EnginePlayoutSession) {
        playoutSession.onMoveApplied = { [weak audio] move, pre, post, byUser in
            let sfx = SoundEffect.forMove(move, pre: pre, post: post, byUser: byUser)
            // Arm, don't play — the board fires the sound when the
            // piece-move animation finishes (see onMoveAnimationCompleted).
            audio?.arm(sfx)
        }
        playoutSession.onUserMoveAnalysing = { [engine] move, pre, post in
            let depth = settings?.moveAnalysisDepth ?? 10
            let budget = SearchBudget.depth(depth)

            let decision = await engine.bestMove(at: pre, skill: 20, budget: budget)
            let postEval = await engine.evaluate(at: post, budget: budget)
            let bestCp = decision?.evaluation?.clampedCp ?? 0
            let actualCp = -postEval.clampedCp
            let isWinning = bestCp >= 200
            let isBrilliant = isBrilliantCandidate(
                userMove: move, pre: pre, post: post,
                userSide: opening.side,
                bestUci: decision?.move.uci,
                bestEvalCp: bestCp,
                actualEvalCp: actualCp
            )
            let quality = MoveQuality.classify(
                bestEvalCp: bestCp,
                actualEvalCp: actualCp,
                bestEvalIsWinning: isWinning,
                isBrilliantCandidate: isBrilliant
            )
            moveAnnotation = MoveAnnotation(
                square: move.end,
                quality: quality,
                id: Date()
            )
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    // MARK: - playout persistence (mirrors DrillView's playout persistence,
    // scoped to the `.punishPlayout` phase family so it can never collide
    // with a drill/playout row for the same (openingId, lineId) — see
    // PersistedPlayoutState.match / .all and CLAUDE.md's collision note.

    /// Whether the active playout reached a terminal state (mate, draw,
    /// resignation, etc.). Drives snapshot cleanup so a finished game
    /// isn't auto-resumed on next launch. Mirrors `DrillView.playoutGameIsOver`.
    private var playoutGameIsOver: Bool {
        if case .gameOver = playout?.status { return true }
        return false
    }

    /// Persist the punish-playout snapshot for this line, creating a new
    /// `PersistedPlayoutState` row (phase `.punishPlayout`) if needed.
    /// Called on every history change (incl. undo) so a relaunch puts the
    /// user back at the current ply. Cleared by
    /// `clearPersistedPunishPlayout` on exit / game end. Mirrors
    /// `DrillView.snapshotPlayoutState`, minus the drill-prefix column —
    /// punish has no book-line prefix to replay ahead of the playout.
    private func snapshotPunishPlayout() {
        guard let p = playout, let startingFEN = playoutStartingFEN else { return }
        let stored = zip(p.history, p.historyByUser).map { (move, byUser) in
            StoredMove(move: move, byUser: byUser)
        }
        let data = (try? JSONEncoder().encode(stored)) ?? Data()
        let oid = opening.id
        let lid = line.id
        let existing = PersistedPlayoutState.match(
            in: persistedPlayouts, openingId: oid, lineId: lid,
            phases: [.punishPlayout]
        )
        if let existing {
            existing.startingFEN = startingFEN
            existing.userSideRaw = opening.side == .black ? "black" : "white"
            existing.engineLevel = p.level.stockfishSkill
            existing.movesData = data
            existing.savedAt = Date()
        } else {
            let new = PersistedPlayoutState(
                openingId: oid,
                lineId: lid,
                startingFEN: startingFEN,
                userSideRaw: opening.side == .black ? "black" : "white",
                engineLevel: p.level.stockfishSkill,
                movesData: data,
                phase: .punishPlayout
            )
            modelContext.insert(new)
        }
        try? modelContext.save()
    }

    /// Resume a previously persisted punish playout. Builds the playout
    /// session at the saved starting position, silently replays the saved
    /// move history into it, wires the live callbacks the way
    /// `startPlayout` does, then hands control back to the user (or kicks
    /// the engine straight into thinking if the saved state says it's the
    /// engine's turn). No-op (and wipes the row) if the snapshot can't be
    /// reconstructed — mirrors `DrillView.restorePlayout`.
    private func restorePunishPlayout(from saved: PersistedPlayoutState) {
        guard let startingPos = Position(fen: saved.startingFEN) else {
            modelContext.delete(saved)
            try? modelContext.save()
            return
        }
        let userSide: Side = saved.userSideRaw == "black" ? .black : .white
        let level = EngineLevel(rawSkill: saved.engineLevel)
        let restoredPlayout = EnginePlayoutSession(
            startingPosition: startingPos,
            userSide: userSide,
            level: level,
            engine: engine
        )
        guard let reconstructed = saved.moves.reconstruct(from: startingPos) else {
            modelContext.delete(saved)
            try? modelContext.save()
            return
        }
        restoredPlayout.restore(history: reconstructed)
        wirePlayoutCallbacks(on: restoredPlayout)
        moveAnnotation = nil
        playoutStartingFEN = saved.startingFEN
        playout = restoredPlayout
        if restoredPlayout.status == .engineThinking {
            Task { await restoredPlayout.bootstrap() }
        }
    }

    /// Remove the persisted punish-playout snapshot for this line
    /// (called when the user exits playout or the game ends — we don't
    /// want to resume into a finished game on next launch). Scoped to
    /// `.punishPlayout` only — a drill/playout row for the same line is
    /// untouched. Mirrors `DrillView.clearPersistedPlayout`.
    private func clearPersistedPunishPlayout() {
        let oid = opening.id
        let lid = line.id
        for row in PersistedPlayoutState.all(
            in: persistedPlayouts, openingId: oid, lineId: lid,
            phases: [.punishPlayout]
        ) {
            modelContext.delete(row)
        }
        try? modelContext.save()
    }

    /// Run the action the user just confirmed via the modal. Uses
    /// `EnginePlayoutSession`'s real draw/resign method names.
    private func executePendingConfirmation(_ kind: PlayoutConfirmation) {
        guard let p = playout else { return }
        switch kind {
        case .draw:
            Task { await p.offerDraw() }
        case .resign:
            p.resign()
        case .exit:
            exitPlayout()
        }
    }

    /// Tear back down to the puzzle. The underlying `PunishSession` was
    /// never touched by the playout, so the puzzle resumes exactly
    /// where it was torn off.
    ///
    /// Known-acceptable limitation: a *restored* punish playout (i.e.
    /// one that survived an app kill), on exit, returns the user to
    /// the freshly-bootstrapped puzzle (the blunder position,
    /// `.waitingForUser`) rather than the exact pre-tear-off puzzle
    /// state — only the playout itself is persisted, not the puzzle's
    /// progress within it. Acceptable for v1; not fixed here.
    private func exitPlayout() {
        clearPersistedPunishPlayout()
        playout = nil
        playoutHint = nil
        moveAnnotation = nil
    }

    /// Asks stockfish at full strength for its preferred move in the
    /// current playout position and stores it for highlight rendering.
    /// Clears the cached hint when neither toggle is on, so stale
    /// highlights don't leak across positions. Mirrors
    /// `DrillView.refreshPlayoutHintIfNeeded`.
    private func refreshPlayoutHintIfNeeded() {
        guard let p = playout, hintShown || solutionShown else {
            playoutHint = nil
            return
        }
        // hints only make sense while the user is on the clock — not
        // mid-engine-think, not at game end, not while a draw modal is up.
        guard p.status == .waitingForUser else {
            playoutHint = nil
            return
        }
        let pos = p.position
        Task {
            let decision = await engine.bestMove(
                at: pos,
                skill: 20,
                budget: .depth(12)
            )
            // discard the result if the position changed underneath
            // (user moved, or playout was exited) — a fresh refresh
            // task is already in flight for the new position.
            guard let current = playout, current.position == pos else {
                return
            }
            playoutHint = decision?.move
        }
    }

    // MARK: - board dressing

    private func boardHighlights(for s: PunishSession) -> [Square: Set<HighlightKind>] {
        var map: [Square: Set<HighlightKind>] = [:]

        // Last move highlight follows whichever board is shown.
        if let p = playout, let last = p.history.last {
            map[last.start, default: []].insert(.lastMove)
            map[last.end, default: []].insert(.lastMove)
        } else if let last = s.history.last {
            map[last.start, default: []].insert(.lastMove)
            map[last.end, default: []].insert(.lastMove)
        }

        if playout != nil {
            // Playout hint comes from stockfish at full strength: hint
            // pulses the source square; solution draws an arrow
            // (handled by `solutionArrow(for:)`) so no static square
            // tints here. The puzzle's own refutation hint/arrow must
            // NOT render while playout is active.
            if hintShown, !solutionShown,
               let uci = playoutHint?.uci,
               let parsed = parseUci(uci) {
                map[parsed.from, default: []].insert(.hintFromPulse)
            }
        } else {
            // Hint = pulse the refutation's source square (solution off).
            // Same pulse-vs-arrow split as `DrillView`.
            if hintShown, !solutionShown, s.status == .waitingForUser,
               let first = s.revealRefutationPV().first,
               let parsed = parseUci(first.uci) {
                map[parsed.from, default: []].insert(.hintFromPulse)
            }
        }
        return map
    }

    /// Arrow for the first move of the refutation PV (puzzle mode) or
    /// the live stockfish best move (playout mode). Puzzle mode shows
    /// it when the solution toggle is on, OR automatically once the
    /// punish has been missed (`.showRefutation`) — the punish analogue
    /// of `DrillView` auto-drawing the book move on `.mistake`. Gated
    /// on `playout == nil` so the puzzle's refutation arrow never
    /// renders while a playout is active.
    private func solutionArrow(for s: PunishSession) -> BoardView.BestMoveArrow? {
        if playout != nil {
            guard solutionShown,
                  let uci = playoutHint?.uci,
                  let parsed = parseUci(uci) else { return nil }
            return BoardView.BestMoveArrow(from: parsed.from, to: parsed.to)
        }
        let show = s.status == .showRefutation
            || (solutionShown && s.status == .waitingForUser)
        guard show,
              let first = s.revealRefutationPV().first,
              let parsed = parseUci(first.uci) else { return nil }
        return BoardView.BestMoveArrow(from: parsed.from, to: parsed.to)
    }

    /// The refutation line as a numbered, wrappable SAN string, e.g.
    /// "3. Nxh6 h4 4. a5 h5 …" — numbered from the blunder position's
    /// move number and side (the user is to move there). Black-to-move
    /// starts with the "N... san" ellipsis form.
    private func numberedRefutation(for s: PunishSession) -> String {
        let pv = s.revealRefutationPV()
        guard !pv.isEmpty else { return "" }
        let fields = s.position.fen.split(separator: " ")
        var moveNo = Int(fields.last ?? "1") ?? 1
        var whiteToMove = (s.userSide == .white)
        var parts: [String] = []
        for (i, m) in pv.enumerated() {
            if whiteToMove {
                parts.append("\(moveNo). \(m.san)")
            } else {
                parts.append(i == 0 ? "\(moveNo)... \(m.san)" : m.san)
                moveNo += 1
            }
            whiteToMove.toggle()
        }
        return parts.joined(separator: " ")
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
