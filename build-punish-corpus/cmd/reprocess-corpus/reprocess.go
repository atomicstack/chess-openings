package main

import (
	"context"
	"fmt"
	"os"

	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/chessx"
	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/config"
	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/corpus"
	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/selection"
	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/uci"
)

// summary tallies what a reprocess run did, for the stderr run report.
type summary struct {
	PositionsIn, PositionsOut     int
	BlundersKept, BlundersDropped int
	CandidatesTotal               int
	RefutationMismatches          int
}

// reprocessor rebuilds a v1 corpus into v2: for each surviving blunder it
// recomputes Candidates (the post-blunder position's top-multiPV replies,
// cached so the app can grade instantly without a live engine) and applies
// the reward filter (drop blunders whose best punish doesn't win enough;
// drop positions left with no blunders).
//
// eng is a uci.Engine (not a concrete *uci.Process) so tests can inject
// uci.Fake instead of booting real Stockfish.
type reprocessor struct {
	eng            uci.Engine
	depth, multiPV int
	cfg            config.Config
}

// Process reprocesses every position in c IN PLACE (c.Positions is replaced
// with a new map — a position with zero surviving blunders is simply absent
// from it) and returns a summary of what happened.
func (r *reprocessor) Process(ctx context.Context, c *corpus.Corpus) summary {
	var s summary
	s.PositionsIn = len(c.Positions)
	out := make(map[string]corpus.Position, len(c.Positions))
	for keyFEN, pos := range c.Positions {
		kept := make([]corpus.Blunder, 0, len(pos.Blunders))
		for _, bl := range pos.Blunders {
			newBl, keep, mismatch := r.processBlunder(ctx, keyFEN, bl)
			if mismatch {
				s.RefutationMismatches++
			}
			if !keep {
				s.BlundersDropped++
				continue
			}
			s.BlundersKept++
			s.CandidatesTotal += len(newBl.Candidates)
			kept = append(kept, newBl)
		}
		if len(kept) == 0 {
			continue
		}
		pos.Blunders = kept
		out[keyFEN] = pos
	}
	c.Positions = out
	s.PositionsOut = len(out)
	return s
}

// processBlunder applies the reward filter first (using the blunder's
// EXISTING refutation — no engine call needed to decide keep/drop), then for
// survivors reconstructs the post-blunder FEN, analyses it, and converts the
// resulting multipv lines into best-first Candidates.
//
// mismatch reports whether candidates[0] disagrees with the stored
// refutation's first move (both compared in king-to-rook form) — logged by
// the caller for the run summary, but does not affect keep/drop.
func (r *reprocessor) processBlunder(ctx context.Context, keyFEN string, bl corpus.Blunder) (out corpus.Blunder, keep bool, mismatch bool) {
	if !selection.PassesRewardFilter(bl.Refutation.EvalAfterCp, bl.Refutation.MateIn, r.cfg) {
		return corpus.Blunder{}, false, false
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
		return corpus.Blunder{}, false, false
	}

	lines, err := r.eng.Analyse(ctx, postFEN, r.depth, r.multiPV)
	if err != nil {
		fmt.Fprintf(os.Stderr, "skip blunder %s at %s: analyse: %v\n", bl.Move.UCI, keyFEN, err)
		return corpus.Blunder{}, false, false
	}

	cands := make([]corpus.Candidate, 0, len(lines))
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
		cands = append(cands, cand)
	}

	if len(cands) > 0 && len(bl.Refutation.PV) > 0 && cands[0].UCI != bl.Refutation.PV[0].UCI {
		mismatch = true
		fmt.Fprintf(os.Stderr, "refutation mismatch at %s move %s: candidates[0]=%s refutation=%s\n",
			keyFEN, bl.Move.UCI, cands[0].UCI, bl.Refutation.PV[0].UCI)
	}

	bl.Candidates = cands
	return bl, true, mismatch
}
