// Command reprocess-corpus rebuilds an existing punish-corpus.json (v1) into
// v2: it drops "boring" blunders (whose best punish doesn't win enough) and
// caches each surviving blunder's top-multiPV candidate replies, so the iOS
// app can grade any user move by table lookup with zero live engine calls.
//
// This is a Stockfish-only pass over an ALREADY-BUILT corpus — it does not
// re-run Maia/Lichess and does not re-derive severity/plausibility.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"

	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/config"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/corpus"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/progress"
)

func main() {
	os.Exit(run())
}

// run does the real work and returns a process exit code, so main itself
// stays a one-liner and defers (engine close, file close) actually fire
// before the process exits.
func run() int {
	var (
		cfgPath = flag.String("config", "", "path to json config")
		in      = flag.String("in", "punish-corpus.json", "input corpus path (v1)")
		out     = flag.String("out", "punish-corpus.json", "output corpus path (v2)")
	)
	flag.Parse()

	cfg, err := config.Load(config.Flags{}, *cfgPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "config error: %v\n", err)
		return 2
	}
	fmt.Fprintf(os.Stderr, "loaded config: depth=%d multipv=%d minRewardCp=%d\n", cfg.StockfishDepth, cfg.MultiPV, cfg.MinRewardCp)

	c, err := loadCorpus(*in)
	if err != nil {
		fmt.Fprintf(os.Stderr, "load error: %v\n", err)
		return 1
	}
	fmt.Fprintf(os.Stderr, "loaded %s: version=%d positions=%d\n", *in, c.Version, len(c.Positions))

	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt)
	defer cancel()

	eng, err := newStockfishProcess(ctx, cfg)
	if err != nil {
		fmt.Fprintf(os.Stderr, "engine init error: %v\n", err)
		return 1
	}
	defer eng.Close()

	rp := &reprocessor{eng: eng, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg, progress: progress.New(os.Stderr)}
	s, procErr := rp.Process(ctx, &c)
	fmt.Fprintf(os.Stderr,
		"positions in=%d out=%d; blunders kept=%d dropped=%d (empty-candidate drops=%d); candidates total=%d; refutation mismatches=%d\n",
		s.PositionsIn, s.PositionsOut, s.BlundersKept, s.BlundersDropped, s.EmptyCandidateDrops, s.CandidatesTotal, s.RefutationMismatches)

	c.Version = 2
	body, err := corpus.Marshal(c)
	if err != nil {
		fmt.Fprintf(os.Stderr, "marshal error: %v\n", err)
		return 1
	}

	// A non-nil procErr means the single-engine serial walk was aborted
	// partway through (dead/crashed engine or a ctrl-c/deadline
	// cancellation) — see reprocessor.Process's doc comment. Never let that
	// silently overwrite a good prior corpus at *out with a truncated one;
	// write the partial result to a clearly-marked sibling file instead so
	// an unattended overnight run leaves a diagnostic trace, and exit
	// non-zero so any wrapping script (or the operator) notices.
	writePath, exitCode := outputForResult(*out, procErr)
	if err := writeAtomic(writePath, body); err != nil {
		fmt.Fprintf(os.Stderr, "write error: %v\n", err)
		return 1
	}
	if procErr != nil {
		fmt.Fprintf(os.Stderr, "run aborted: %v\n", procErr)
		fmt.Fprintf(os.Stderr, "wrote PARTIAL corpus to %s (did NOT overwrite %s); exiting non-zero\n", writePath, *out)
		return exitCode
	}
	fmt.Fprintf(os.Stderr, "wrote %s (%d positions)\n", writePath, len(c.Positions))
	return exitCode
}

// outputForResult decides where the reprocessed corpus body should be
// written and what exit code the process should use, based on whether
// Process completed cleanly. Split out from run() as a small pure function
// so this decision (the core of the CRITICAL fix: never clobber *out on an
// incomplete run) is unit-testable without booting a real engine.
func outputForResult(out string, procErr error) (path string, exitCode int) {
	if procErr != nil {
		return out + ".partial", 1
	}
	return out, 0
}

// loadCorpus reads and decodes a corpus.Corpus from path. corpus.Corpus's own
// json tags (the same ones corpus.Marshal writes) round-trip directly through
// encoding/json — no custom unmarshal is needed on the read side.
func loadCorpus(path string) (corpus.Corpus, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return corpus.Corpus{}, err
	}
	var c corpus.Corpus
	if err := json.Unmarshal(b, &c); err != nil {
		return corpus.Corpus{}, fmt.Errorf("unmarshal %s: %w", path, err)
	}
	return c, nil
}

// writeAtomic writes body to a temp file in the same directory as path, then
// renames it into place — same pattern as internal/lichess's cache writer:
// Rename is atomic on the same filesystem, so a reader never observes a
// half-written punish-corpus.json. Unlike the lichess cache (best-effort),
// a failure here is surfaced to the caller — losing a freshly reprocessed
// corpus silently would be far more costly than a cache miss.
func writeAtomic(path string, body []byte) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, "reprocess-corpus-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(body); err != nil {
		tmp.Close()
		os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		os.Remove(tmpName)
		return err
	}
	return nil
}
