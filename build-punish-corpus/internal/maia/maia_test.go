package maia

import (
	"context"
	"testing"

	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/bands"
	"github.com/mattkoscica/chess-openings/build-punish-corpus/internal/uci"
)

func TestParseMaiaPolicy_ExtractsPerMoveP(t *testing.T) {
	// Real lc0 VerboseMoveStats output (captured from lc0 0.31 + maia-1100):
	// the move token is followed by "(<idx> ) N: <n> (+ <m>)" BEFORE "(P: ..%)".
	sample := []string{
		"info string e2e4  (322 ) N:       0 (+ 0) (P: 45.20%) (WL:  -.-----) (D: -.---) (M:  -.-) (Q:  0.04558) (U: 0.87468) (S:  0.92027) (V:  -.----) ",
		"info string d2d4  (293 ) N:       0 (+ 0) (P: 30.10%) (WL:  -.-----) (D: -.---) (M:  -.-) (Q:  0.04558) (U: 0.37705) (S:  0.42264) (V:  -.----) ",
		"info string g1f3  (159 ) N:       0 (+ 0) (P: 10.00%) (WL:  -.-----) (D: -.---) (M:  -.-) (Q:  0.04558) (U: 0.07618) (S:  0.12177) (V:  -.----) ",
		"info string node  (  20) N:       1 (+ 0) (P:  0.00%) (WL:  0.04324) (D: 0.037) (M:  0.0) (Q:  0.04324) (V:  0.0456) ",
		"bestmove e2e4",
	}
	p := parseMaiaPolicy(sample)
	// the "node" summary line must be skipped (not a real move).
	if len(p) != 3 {
		t.Fatalf("want 3 moves, got %d: %v", len(p), p)
	}
	if _, ok := p["node"]; ok {
		t.Errorf("the 'node' summary line must be skipped, got key %q", "node")
	}
	if got := p["e2e4"]; got < 0.45 || got > 0.46 {
		t.Errorf("e2e4 P = %.3f, want ~0.452", got)
	}
}

func TestBandProbs_BeginnerHasNoMaia(t *testing.T) {
	s := New(nil) // beginner path must not touch the engine
	got, err := s.BandProbs(context.Background(), "fen", "beginner")
	if err != nil {
		t.Fatal(err)
	}
	if got != nil {
		t.Errorf("beginner should yield nil maia probs, got %v", got)
	}
}

func TestBandProbs_AveragesAcrossBandNets(t *testing.T) {
	fen := "fen"

	net1500 := uci.NewFake()
	net1500.RawScript[fen] = []string{
		"info string e2e4  (322 ) N:       0 (+ 0) (P: 40.00%) (WL:  -.-----) (Q:  0.0) (U: 0.0) (S:  0.0) (V:  -.----) ",
		"bestmove e2e4",
	}
	net1700 := uci.NewFake()
	net1700.RawScript[fen] = []string{
		"info string e2e4  (322 ) N:       0 (+ 0) (P: 60.00%) (WL:  -.-----) (Q:  0.0) (U: 0.0) (S:  0.0) (V:  -.----) ",
		"bestmove e2e4",
	}

	engines := map[string]uci.Engine{
		"maia-1500": net1500,
		"maia-1700": net1700,
	}
	s := New(func(net string) uci.Engine { return engines[net] })

	got, err := s.BandProbs(context.Background(), fen, bands.Advanced)
	if err != nil {
		t.Fatal(err)
	}
	if got == nil {
		t.Fatal("want non-nil averaged probs for advanced band")
	}
	if p := got["e2e4"]; p < 0.499 || p > 0.501 {
		t.Errorf("e2e4 averaged P = %.3f, want ~0.5 (average of 0.40 and 0.60)", p)
	}
}
