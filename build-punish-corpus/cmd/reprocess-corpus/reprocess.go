package main

import (
	"context"
	"fmt"
	"os"

	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/chessx"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/config"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/corpus"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/pipeline"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/progress"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/selection"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/stockfish"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/uci"
)

// summary tallies what a reprocess run did, for the stderr run report.
type summary struct {
	PositionsIn, PositionsOut     int
	BlundersKept, BlundersDropped int
	CandidatesTotal               int
	RefutationMismatches          int
	// EmptyCandidateDrops counts kept-by-reward-filter blunders whose fresh
	// analysis produced zero usable candidates (every multipv line's PV was
	// empty). Counted separately from the generic BlundersDropped tally so
	// an operator can tell "boring, filtered out" apart from "analysis came
	// back unusable" at a glance.
	EmptyCandidateDrops int
}

// reprocessor rebuilds a v1 corpus into v2: for each surviving blunder it
// recomputes Candidates (the post-blunder position's top-multiPV replies,
// cached so the app can grade instantly without a live engine) and applies
// the reward filter (drop blunders whose best punish doesn't win enough;
// drop positions left with no blunders).
//
// eng is a uci.Engine (not a concrete *uci.Process) so tests can inject
// uci.Fake instead of booting real Stockfish.
//
// The tool deliberately runs ONE Stockfish process for a serial walk (see
// cmd/reprocess-corpus/engine.go's doc comment) — there is no pool and no
// respawn-on-death like cmd/build-corpus's enginePool. That makes any
// Analyse error fatal to the whole run rather than a per-blunder concern:
// see processBlunder's doc comment.
type reprocessor struct {
	eng            uci.Engine
	depth, multiPV int
	cfg            config.Config
	// progress is optional (nil is valid and simply disables ticks) so
	// existing tests that construct a reprocessor without setting it keep
	// working unchanged.
	progress *progress.Emitter
}

// Process reprocesses every position in c IN PLACE (c.Positions is replaced
// with a new map — a position with zero surviving blunders is simply absent
// from it) and returns a summary of what happened.
//
// A non-nil returned error means the run was ABORTED partway through — a
// dead or cancelled engine (see processBlunder) or a context cancellation
// observed between positions/blunders — and the summary/corpus reflect only
// the positions that completed before the abort. The caller (main.go) MUST
// treat a non-nil error as "did not complete cleanly" and must not let it
// overwrite a good prior corpus: an aborted run's output is silently
// truncated, and looks deceptively like a smaller-but-valid corpus otherwise.
func (r *reprocessor) Process(ctx context.Context, c *corpus.Corpus) (summary, error) {
	var s summary
	s.PositionsIn = len(c.Positions)
	if r.progress != nil {
		r.progress.Phase("reprocess", s.PositionsIn)
	}
	out := make(map[string]corpus.Position, len(c.Positions))

	for keyFEN, pos := range c.Positions {
		// Checked at the top of every position, not just relied upon via
		// Analyse's own ctx-awareness: a cancellation observed BETWEEN
		// blunders (e.g. right after the engine died and this loop is about
		// to start the next position) must still stop the walk instead of
		// racing through remaining positions producing meaningless
		// all-dropped results that still look like a completed run.
		if err := ctx.Err(); err != nil {
			c.Positions = out
			s.PositionsOut = len(out)
			return s, fmt.Errorf("reprocess aborted before position %s: %w", keyFEN, err)
		}
		kept := make([]corpus.Blunder, 0, len(pos.Blunders))
		for _, bl := range pos.Blunders {
			newBl, keep, mismatch, emptyCandidates, fatal := r.processBlunder(ctx, keyFEN, bl)
			if fatal != nil {
				c.Positions = out
				s.PositionsOut = len(out)
				return s, fmt.Errorf("reprocess aborted at position %s blunder %s: %w", keyFEN, bl.Move.UCI, fatal)
			}
			if mismatch {
				s.RefutationMismatches++
			}
			if emptyCandidates {
				s.EmptyCandidateDrops++
			}
			if !keep {
				s.BlundersDropped++
				continue
			}
			s.BlundersKept++
			s.CandidatesTotal += len(newBl.Candidates)
			kept = append(kept, newBl)
		}
		if r.progress != nil {
			r.progress.Tick(keyFEN)
		}
		if len(kept) == 0 {
			continue
		}
		pos.Blunders = kept
		out[keyFEN] = pos
	}
	c.Positions = out
	s.PositionsOut = len(out)
	return s, nil
}

// processBlunder applies the reward filter first (using the blunder's
// EXISTING refutation — no engine call needed to decide keep/drop), then for
// survivors reconstructs the post-blunder FEN, analyses it, and converts the
// resulting multipv lines into best-first Candidates.
//
// A non-nil fatal return means the run's single Stockfish engine failed —
// either a genuine crash/OOM/broken-pipe or a context cancellation — and the
// caller (Process) MUST abort the whole run rather than treat this like an
// ordinary per-blunder skip. This reprocessor has exactly one engine and no
// respawn (unlike cmd/build-corpus's pooled engines), so once Analyse fails
// there is nothing sensible left to try: every remaining blunder would fail
// identically and instantly, and folding that into the benign skip path
// would silently race the walk to a truncated-but-"successful"-looking
// summary — precisely the unattended-overnight-run failure this guards
// against. FEN/SAN reconstruction errors below are a different story: they
// are pure local computation (chessx), never touch the engine, and stay on
// the benign skip+log path (keep=false, fatal=nil) exactly as before.
//
// emptyCandidates reports a blunder that passed the reward filter and got a
// successful Analyse call, but for which every multipv line's PV was empty
// (so zero Candidates could be built). The caller drops it (keep is already
// false in this case) instead of shipping a Blunder with an empty
// Candidates array, which would otherwise slip past the
// candidates[0]==refutation mismatch check below (it only runs when
// len(cands)>0) and violate that invariant silently.
//
// mismatch reports whether candidates[0] disagrees with the stored
// refutation's first move (both compared in king-to-rook form) — logged by
// the caller for the run summary, but does not affect keep/drop.
func (r *reprocessor) processBlunder(ctx context.Context, keyFEN string, bl corpus.Blunder) (out corpus.Blunder, keep bool, mismatch bool, emptyCandidates bool, fatal error) {
	if !selection.PassesRewardFilter(bl.Refutation.EvalAfterCp, bl.Refutation.MateIn, r.cfg) {
		return corpus.Blunder{}, false, false, false, nil
	}

	// Reconstruct the post-blunder FEN (USER to move): the map key is a
	// normalized 4-field FEN (opponent to move) — append " 0 1" to make it
	// full for corentings/chess, convert the stored king-to-rook blunder uci
	// to standard, then apply it.
	fullKeyFEN := keyFEN + " 0 1"
	stdUCI := chessx.ToStandardCastleUCI(fullKeyFEN, bl.Move.UCI)
	postFEN, err := chessx.ApplyUCI(fullKeyFEN, stdUCI)
	if err != nil {
		fmt.Fprintf(os.Stderr, "skip blunder %s at %s: reconstruct post-blunder fen: %v\n", bl.Move.UCI, keyFEN, err)
		return corpus.Blunder{}, false, false, false, nil
	}

	lines, err := r.eng.Analyse(ctx, postFEN, r.depth, r.multiPV)
	if err != nil {
		return corpus.Blunder{}, false, false, false, fmt.Errorf("engine analyse %s (blunder %s at %s): %w", postFEN, bl.Move.UCI, keyFEN, err)
	}

	cands := make([]corpus.Candidate, 0, len(lines))
	var best uci.Line
	for _, l := range lines {
		if len(l.PV) == 0 {
			continue
		}
		replyUCI := l.PV[0]
		san, err := chessx.SANForUCI(postFEN, replyUCI)
		if err != nil {
			fmt.Fprintf(os.Stderr, "skip candidate %s at %s: san: %v\n", replyUCI, postFEN, err)
			continue
		}
		cand := corpus.Candidate{
			SAN:    san,
			UCI:    chessx.ToChessKitCastleUCI(postFEN, replyUCI),
			EvalCp: l.ScoreCp,
		}
		if l.HasMate {
			m := l.Mate
			cand.MateIn = &m
		}
		if len(cands) == 0 {
			best = l
		}
		cands = append(cands, cand)
	}

	if len(cands) == 0 {
		fmt.Fprintf(os.Stderr, "drop blunder %s at %s: analysis produced no usable candidates (every multipv line had an empty PV)\n", bl.Move.UCI, keyFEN)
		return corpus.Blunder{}, false, false, true, nil
	}

	if len(bl.Refutation.PV) > 0 && cands[0].UCI != bl.Refutation.PV[0].UCI {
		mismatch = true
		fmt.Fprintf(os.Stderr, "refutation mismatch at %s move %s: candidates[0]=%s refutation=%s\n",
			keyFEN, bl.Move.UCI, cands[0].UCI, bl.Refutation.PV[0].UCI)
	}

	// A fresh search can change both the best move and its score. Use
	// the same search for the revealed line and every grading path.
	if !selection.PassesRewardFilter(best.ScoreCp, cands[0].MateIn, r.cfg) {
		return corpus.Blunder{}, false, mismatch, false, nil
	}
	bl.Refutation = pipeline.ToRefutation(postFEN, stockfish.Refutation{
		PV: best.PV, EvalAfterCp: best.ScoreCp, MateIn: best.Mate, HasMate: best.HasMate,
	})
	bl.Candidates = cands
	return bl, true, mismatch, false, nil
}
