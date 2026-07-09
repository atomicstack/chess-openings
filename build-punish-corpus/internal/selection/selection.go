package selection

import (
	"sort"

	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/bands"
	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/config"
)

type Raw struct {
	MoveUCI string
	Drop    int
	PerBand map[string]float64
	// LeadsToMate marks a candidate that hands the user a forced mate. Such
	// moves bypass the MaxEvalDropCp upper bound (kept as bonus punish content)
	// but still face every other gate.
	LeadsToMate bool
}

type Candidate struct {
	MoveUCI    string
	EvalDropCp int
	Plaus      float64 // best qualifying band plausibility
	Bands      []string
}

func Select(in []Raw, cfg config.Config) []Candidate {
	var cands []Candidate
	for _, r := range in {
		if r.Drop < cfg.MinEvalDropCp {
			continue
		}
		// The upper bound excludes catastrophic material self-immolation — but a
		// blunder that allows a forced mate is desirable punish content, so it
		// bypasses the ceiling.
		if !r.LeadsToMate && r.Drop > cfg.MaxEvalDropCp {
			continue
		}
		var qual []string
		best := 0.0
		for _, b := range bands.All() {
			if p := r.PerBand[string(b)]; p >= cfg.MinPlausibility {
				qual = append(qual, string(b))
				if p > best {
					best = p
				}
			}
		}
		if len(qual) == 0 {
			continue
		}
		cands = append(cands, Candidate{MoveUCI: r.MoveUCI, EvalDropCp: r.Drop, Plaus: best, Bands: qual})
	}
	sort.Slice(cands, func(a, b int) bool {
		sa := cands[a].Plaus * float64(cands[a].EvalDropCp)
		sb := cands[b].Plaus * float64(cands[b].EvalDropCp)
		if sa != sb {
			return sa > sb
		}
		return cands[a].MoveUCI < cands[b].MoveUCI // deterministic tie-break
	})
	if len(cands) > cfg.MaxBlundersPerPosition {
		cands = cands[:cfg.MaxBlundersPerPosition]
	}
	return cands
}

// PassesRewardFilter reports whether a blunder's refutation rewards the user
// enough to keep the blunder: either it hands the user a positive mate, or
// evalAfterCp (the eval, user POV, after the refutation) is at least
// cfg.MinRewardCp centipawns. A blunder that fails this is "boring" — the
// opponent erred, but not badly enough to be worth drilling.
//
// mateIn mirrors corpus.Refutation.MateIn's convention: nil means no forced
// mate, positive means the user mates in that many moves, negative means the
// user gets mated — only a positive mate bypasses the cp threshold.
func PassesRewardFilter(evalAfterCp int, mateIn *int, cfg config.Config) bool {
	if mateIn != nil && *mateIn > 0 {
		return true
	}
	return evalAfterCp >= cfg.MinRewardCp
}
