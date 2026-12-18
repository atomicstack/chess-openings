package main

import (
	"context"
	"strconv"

	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/config"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/uci"
)

// prefixedCommand mirrors cmd/build-corpus/deps.go's helper of the same
// name: it builds the exec name+args for an engine, optionally wrapped by
// cfg.EnginePrefix (e.g. ["supernice"]) to run it at low CPU priority. The
// wrapper must exec-chain to the engine so the spawned child IS the engine
// and stays killable (supernice uses `exec`).
func prefixedCommand(prefix []string, bin string) (string, []string) {
	if len(prefix) == 0 {
		return bin, nil
	}
	args := append(append([]string{}, prefix[1:]...), bin)
	return prefix[0], args
}

// newStockfishProcess mirrors cmd/build-corpus/deps.go's helper of the same
// name — a single-threaded Stockfish uci.Process wired identically to the
// generator's pooled engines (Threads=1, Hash from config, EnginePrefix
// honored). The reprocess tool needs only ONE engine: it walks the corpus
// positions serially rather than fanning out over a worker pool.
func newStockfishProcess(ctx context.Context, cfg config.Config) (*uci.Process, error) {
	name, args := prefixedCommand(cfg.EnginePrefix, cfg.StockfishPath)
	proc, err := uci.NewProcess(ctx, name, args...)
	if err != nil {
		return nil, err
	}
	if err := proc.SetOption("Threads", "1"); err != nil {
		proc.Close()
		return nil, err
	}
	if err := proc.SetOption("Hash", strconv.Itoa(cfg.HashMB)); err != nil {
		proc.Close()
		return nil, err
	}
	if err := proc.IsReady(); err != nil {
		proc.Close()
		return nil, err
	}
	return proc, nil
}
