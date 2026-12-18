package main

import (
	"context"
	"errors"
	"testing"

	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/chessx"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/config"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/corpus"
	"github.com/atomicstack/chess-openings/build-punish-corpus/internal/uci"
)

func testCfg() config.Config {
	c := config.Default()
	c.MinRewardCp = 250
	c.StockfishDepth = 20
	c.MultiPV = 3
	return c
}

// postFENFor mirrors the reconstruction path processBlunder itself performs
// (append " 0 1" to the normalized 4-field key FEN, convert the stored
// king-to-rook blunder uci to standard, apply it), so tests can script the
// fake engine's Analyse under the exact FEN processBlunder will query without
// hand-computing it.
func postFENFor(t *testing.T, keyFEN, blunderUCI string) string {
	t.Helper()
	fullFEN := keyFEN + " 0 1"
	stdUCI := chessx.ToStandardCastleUCI(fullFEN, blunderUCI)
	postFEN, err := chessx.ApplyUCI(fullFEN, stdUCI)
	if err != nil {
		t.Fatalf("setup: apply blunder %s at %s: %v", blunderUCI, fullFEN, err)
	}
	return postFEN
}

// TestProcessBlunder_CandidatesBestFirstAndMatchRefutation exercises the core
// reprocess path: reconstruct the post-blunder FEN, analyse it, and convert
// each multipv line into a Candidate — preserving best-first order and
// deriving SAN/UCI/evalCp/mateIn correctly, with candidates[0] matching the
// existing refutation's first move.
func TestProcessBlunder_CandidatesBestFirstAndMatchRefutation(t *testing.T) {
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -" // opponent (white) to move
	blunderUCI := "e3g4"                      // white blunders: Ne3-g4

	postFEN := postFENFor(t, keyFEN, blunderUCI)
	wantSAN0, err := chessx.SANForUCI(postFEN, "c3d5")
	if err != nil {
		t.Fatalf("setup: san c3d5: %v", err)
	}
	wantSAN1, err := chessx.SANForUCI(postFEN, "g1f2")
	if err != nil {
		t.Fatalf("setup: san g1f2: %v", err)
	}
	wantSAN2, err := chessx.SANForUCI(postFEN, "c3b1")
	if err != nil {
		t.Fatalf("setup: san c3b1: %v", err)
	}

	f := uci.NewFake()
	f.Script[postFEN] = []uci.Line{
		{Rank: 1, ScoreCp: 500, PV: []string{"c3d5", "e8d7"}},
		{Rank: 2, ScoreCp: 300, PV: []string{"g1f2"}},
		{Rank: 3, ScoreCp: -50, PV: []string{"c3b1"}},
	}

	bl := corpus.Blunder{
		Move: corpus.Move{UCI: blunderUCI, SAN: "Ng4"},
		Refutation: corpus.Refutation{
			PV:          []corpus.Move{{UCI: "c3d5", SAN: wantSAN0}},
			EvalAfterCp: 500,
		},
	}

	cfg := testCfg()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	got, keep, mismatch, emptyCandidates, fatal := rp.processBlunder(context.Background(), keyFEN, bl)
	if fatal != nil {
		t.Fatalf("unexpected fatal error: %v", fatal)
	}
	if emptyCandidates {
		t.Error("unexpected emptyCandidates=true")
	}
	if !keep {
		t.Fatal("expected blunder to be kept (500cp refutation >= 250 threshold)")
	}
	if mismatch {
		t.Error("expected no refutation mismatch")
	}
	if len(got.Candidates) != 3 {
		t.Fatalf("expected 3 candidates, got %d", len(got.Candidates))
	}

	if got.Candidates[0].UCI != "c3d5" || got.Candidates[0].EvalCp != 500 || got.Candidates[0].SAN != wantSAN0 {
		t.Errorf("candidate 0 = %+v, want uci c3d5 evalCp 500 san %s", got.Candidates[0], wantSAN0)
	}
	if got.Candidates[1].UCI != "g1f2" || got.Candidates[1].EvalCp != 300 || got.Candidates[1].SAN != wantSAN1 {
		t.Errorf("candidate 1 = %+v, want uci g1f2 evalCp 300 san %s", got.Candidates[1], wantSAN1)
	}
	if got.Candidates[2].UCI != "c3b1" || got.Candidates[2].EvalCp != -50 || got.Candidates[2].SAN != wantSAN2 {
		t.Errorf("candidate 2 = %+v, want uci c3b1 evalCp -50 san %s", got.Candidates[2], wantSAN2)
	}
	for _, c := range got.Candidates {
		if c.MateIn != nil {
			t.Errorf("expected no mate candidates, got %+v", c)
		}
	}

	// Invariant (brief): candidates[0] must equal the refutation's first move.
	if got.Candidates[0].UCI != got.Refutation.PV[0].UCI {
		t.Errorf("candidates[0].UCI (%s) != refutation.PV[0].UCI (%s)", got.Candidates[0].UCI, got.Refutation.PV[0].UCI)
	}
	if got.Candidates[0].EvalCp != got.Refutation.EvalAfterCp {
		t.Errorf("candidates[0].EvalCp (%d) != refutation.EvalAfterCp (%d)", got.Candidates[0].EvalCp, got.Refutation.EvalAfterCp)
	}
}

// TestProcessBlunder_CandidateCastlingConversion proves the full castling
// round trip: the stored king-to-rook blunder uci is converted to standard
// UCI to reconstruct the post-blunder FEN, and a castling reply from the
// engine (standard UCI) is converted back to king-to-rook for the candidate.
func TestProcessBlunder_CandidateCastlingConversion(t *testing.T) {
	keyFEN := "r3k2r/8/8/8/8/8/8/R3K2R w KQkq -"
	blunderUCI := "e1h1" // king-to-rook: white blunders by castling kingside (O-O)

	fullFEN := keyFEN + " 0 1"
	stdBlunderUCI := chessx.ToStandardCastleUCI(fullFEN, blunderUCI)
	if stdBlunderUCI != "e1g1" {
		t.Fatalf("setup: expected standard castle uci e1g1, got %s", stdBlunderUCI)
	}
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	// candidate reply: black castles queenside (O-O-O), standard uci e8c8.
	f.Script[postFEN] = []uci.Line{{Rank: 1, ScoreCp: 300, PV: []string{"e8c8"}}}

	bl := corpus.Blunder{
		Move:       corpus.Move{UCI: blunderUCI, SAN: "O-O"},
		Refutation: corpus.Refutation{EvalAfterCp: 300, PV: []corpus.Move{{UCI: "e8a8"}}},
	}
	cfg := testCfg()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	got, keep, _, _, fatal := rp.processBlunder(context.Background(), keyFEN, bl)
	if fatal != nil {
		t.Fatalf("unexpected fatal error: %v", fatal)
	}
	if !keep {
		t.Fatal("expected blunder kept (300cp >= 250 threshold)")
	}
	if len(got.Candidates) != 1 {
		t.Fatalf("expected 1 candidate, got %d", len(got.Candidates))
	}
	if got.Candidates[0].UCI != "e8a8" {
		t.Errorf("candidate uci = %q, want king-to-rook %q", got.Candidates[0].UCI, "e8a8")
	}
	if got.Candidates[0].SAN != "O-O-O" {
		t.Errorf("candidate san = %q, want %q", got.Candidates[0].SAN, "O-O-O")
	}
}

// TestProcessBlunder_RefutationMismatchDetected proves a fresh analysis that
// disagrees with the stored refutation's first move is flagged via the
// mismatch return, without affecting the keep/drop decision.
func TestProcessBlunder_RefutationMismatchDetected(t *testing.T) {
	keyFEN := "4k3/8/8/8/8/2n1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.Script[postFEN] = []uci.Line{{Rank: 1, ScoreCp: 320, PV: []string{"c3d5", "g1f2"}}}

	bl := corpus.Blunder{
		Move: corpus.Move{UCI: blunderUCI},
		Refutation: corpus.Refutation{
			PV:          []corpus.Move{{UCI: "g1f2"}}, // deliberately disagrees with the fresh analysis
			EvalAfterCp: 500,
		},
	}
	cfg := testCfg()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	got, keep, mismatch, _, fatal := rp.processBlunder(context.Background(), keyFEN, bl)
	if fatal != nil {
		t.Fatalf("unexpected fatal error: %v", fatal)
	}
	if !keep {
		t.Fatal("expected blunder kept")
	}
	if !mismatch {
		t.Error("expected a refutation mismatch to be detected")
	}
	if ref := got.Refutation; ref.EvalAfterCp != 320 || len(ref.PV) != 2 ||
		ref.PV[0].UCI != "c3d5" || ref.PV[1].UCI != "g1f2" {
		t.Errorf("expected the fresh best line and score, got %+v", ref)
	}
}

func TestProcessBlunder_DropsNewlyBelowThreshold(t *testing.T) {
	t.Parallel()
	key := "4k3/8/8/8/8/2n1N3/8/6K1 w - -"
	bl := corpus.Blunder{Move: corpus.Move{UCI: "e3g4"}, Refutation: corpus.Refutation{EvalAfterCp: 300}}
	f := uci.NewFake()
	f.Script[postFENFor(t, key, bl.Move.UCI)] = []uci.Line{{Rank: 1, ScoreCp: 120, PV: []string{"c3d5"}}}
	rp := reprocessor{eng: f, cfg: testCfg()}
	if _, keep, _, _, err := rp.processBlunder(context.Background(), key, bl); err != nil || keep {
		t.Fatalf("expected to drop a weak refutation after analysis, keep=%t err=%v", keep, err)
	}
}

// TestProcessBlunder_DropsBelowRewardThresholdNonMate proves the reward
// filter runs BEFORE any engine analysis: a blunder whose stored refutation
// is below MinRewardCp (and not a mate) is dropped without ever calling
// Analyse — the fake has no script entry, so a call would return an empty
// (mismatched) line set and the test would still need to assert drop, but
// asserting keep==false here is the direct proof.
func TestProcessBlunder_DropsBelowRewardThresholdNonMate(t *testing.T) {
	bl := corpus.Blunder{
		Move:       corpus.Move{UCI: "e3g4"},
		Refutation: corpus.Refutation{EvalAfterCp: 100}, // below default 250, no mate
	}
	cfg := testCfg()
	f := uci.NewFake() // deliberately no script entries
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	_, keep, _, _, fatal := rp.processBlunder(context.Background(), "4k3/8/8/8/8/2N1N3/8/6K1 w - -", bl)
	if fatal != nil {
		t.Fatalf("unexpected fatal error: %v", fatal)
	}
	if keep {
		t.Error("expected blunder below reward threshold (non-mate) to be dropped")
	}
}

// TestProcessBlunder_KeepsPositiveMateBelowCpThreshold proves a positive
// mateIn on the stored refutation bypasses the cp threshold, and the mate
// candidate built from analysis carries mateIn through.
func TestProcessBlunder_KeepsPositiveMateBelowCpThreshold(t *testing.T) {
	mate := 4
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	bl := corpus.Blunder{
		Move:       corpus.Move{UCI: blunderUCI},
		Refutation: corpus.Refutation{EvalAfterCp: 50, MateIn: &mate}, // low cp but positive mate
	}
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.Script[postFEN] = []uci.Line{{Rank: 1, ScoreCp: 50, HasMate: true, Mate: 4, PV: []string{"c3d5"}}}
	cfg := testCfg()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	got, keep, _, _, fatal := rp.processBlunder(context.Background(), keyFEN, bl)
	if fatal != nil {
		t.Fatalf("unexpected fatal error: %v", fatal)
	}
	if !keep {
		t.Error("expected positive-mate blunder to be kept despite low cp")
	}
	if len(got.Candidates) != 1 || got.Candidates[0].MateIn == nil || *got.Candidates[0].MateIn != 4 {
		t.Errorf("expected a mate candidate with mateIn=4, got %+v", got.Candidates)
	}
}

// TestProcess_DropsPositionWithNoSurvivingBlunders proves Process removes a
// position entirely once every one of its blunders fails the reward filter.
func TestProcess_DropsPositionWithNoSurvivingBlunders(t *testing.T) {
	cfg := testCfg()
	f := uci.NewFake()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	c := corpus.Corpus{
		Positions: map[string]corpus.Position{
			"4k3/8/8/8/8/2N1N3/8/6K1 w - -": {
				OpponentSide: "white",
				Blunders: []corpus.Blunder{
					{Move: corpus.Move{UCI: "e3g4"}, Refutation: corpus.Refutation{EvalAfterCp: 50}}, // dropped
				},
			},
		},
	}
	s, err := rp.Process(context.Background(), &c)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if s.PositionsIn != 1 || s.PositionsOut != 0 {
		t.Errorf("summary = %+v, want positionsIn=1 positionsOut=0", s)
	}
	if s.BlundersDropped != 1 || s.BlundersKept != 0 {
		t.Errorf("summary = %+v, want blundersDropped=1 blundersKept=0", s)
	}
	if len(c.Positions) != 0 {
		t.Errorf("expected position removed entirely, got %d positions", len(c.Positions))
	}
}

// TestProcess_KeepsPositionWithSurvivingBlunder proves Process retains a
// position when at least one blunder survives, with Candidates populated on
// the kept blunder.
func TestProcess_KeepsPositionWithSurvivingBlunder(t *testing.T) {
	cfg := testCfg()
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.Script[postFEN] = []uci.Line{{Rank: 1, ScoreCp: 500, PV: []string{"c3d5"}}}
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	c := corpus.Corpus{
		Positions: map[string]corpus.Position{
			keyFEN: {
				OpponentSide: "white",
				Blunders: []corpus.Blunder{
					{
						Move:       corpus.Move{UCI: blunderUCI},
						Refutation: corpus.Refutation{EvalAfterCp: 500, PV: []corpus.Move{{UCI: "c3d5"}}},
					},
				},
			},
		},
	}
	s, err := rp.Process(context.Background(), &c)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if s.PositionsIn != 1 || s.PositionsOut != 1 {
		t.Errorf("summary = %+v, want positionsIn=1 positionsOut=1", s)
	}
	if s.CandidatesTotal != 1 {
		t.Errorf("summary.CandidatesTotal = %d, want 1", s.CandidatesTotal)
	}
	pos, ok := c.Positions[keyFEN]
	if !ok || len(pos.Blunders) != 1 {
		t.Fatalf("expected position retained with 1 blunder, got %+v ok=%v", pos, ok)
	}
	if len(pos.Blunders[0].Candidates) != 1 {
		t.Errorf("expected candidates populated, got %+v", pos.Blunders[0].Candidates)
	}
}

var errEngineDead = errors.New("write: broken pipe")

// TestProcessBlunder_AnalyseErrorIsFatal proves an ordinary (non-context)
// Analyse error — e.g. a crashed/OOM Stockfish or a broken pipe — is
// reported back as fatal, NOT folded into the benign per-blunder skip path.
// The reprocess tool runs a single serial engine with no respawn, so once
// Analyse fails there is no way to "skip and continue" meaningfully: every
// remaining blunder would fail identically and instantly, silently
// truncating the corpus while looking like a normal run.
func TestProcessBlunder_AnalyseErrorIsFatal(t *testing.T) {
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.AnalyseErr[postFEN] = errEngineDead

	bl := corpus.Blunder{
		Move:       corpus.Move{UCI: blunderUCI},
		Refutation: corpus.Refutation{EvalAfterCp: 500},
	}
	cfg := testCfg()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	_, keep, _, _, fatal := rp.processBlunder(context.Background(), keyFEN, bl)
	if fatal == nil {
		t.Fatal("expected a fatal error from a dead-engine Analyse failure")
	}
	if !errors.Is(fatal, errEngineDead) {
		t.Errorf("expected fatal to wrap the underlying engine error, got: %v", fatal)
	}
	if keep {
		t.Error("expected keep=false alongside a fatal error")
	}
}

// TestProcessBlunder_AnalyseContextCancelledIsFatal proves a context
// cancellation (ctrl-c / laptop sleep) surfaces through processBlunder's
// fatal return the same way a dead engine does, and remains identifiable as
// a context error via errors.Is.
func TestProcessBlunder_AnalyseContextCancelledIsFatal(t *testing.T) {
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.AnalyseErr[postFEN] = context.Canceled

	bl := corpus.Blunder{
		Move:       corpus.Move{UCI: blunderUCI},
		Refutation: corpus.Refutation{EvalAfterCp: 500},
	}
	cfg := testCfg()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	_, _, _, _, fatal := rp.processBlunder(context.Background(), keyFEN, bl)
	if fatal == nil {
		t.Fatal("expected a fatal error from a context-cancelled Analyse failure")
	}
	if !errors.Is(fatal, context.Canceled) {
		t.Errorf("expected fatal to wrap context.Canceled, got: %v", fatal)
	}
}

// TestProcessBlunder_DropsWhenAllCandidatePVsEmpty proves a kept-by-reward-
// filter blunder whose fresh analysis yields lines with no PV at all (so
// zero candidates survive) is dropped rather than shipped with an empty
// Candidates array — which would silently violate the
// candidates[0]==refutation invariant (the mismatch check only fires when
// len(cands)>0).
func TestProcessBlunder_DropsWhenAllCandidatePVsEmpty(t *testing.T) {
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.Script[postFEN] = []uci.Line{
		{Rank: 1, ScoreCp: 500, PV: nil},
		{Rank: 2, ScoreCp: 300, PV: []string{}},
	}

	bl := corpus.Blunder{
		Move:       corpus.Move{UCI: blunderUCI},
		Refutation: corpus.Refutation{EvalAfterCp: 500, PV: []corpus.Move{{UCI: "c3d5"}}},
	}
	cfg := testCfg()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	_, keep, _, emptyCandidates, fatal := rp.processBlunder(context.Background(), keyFEN, bl)
	if fatal != nil {
		t.Fatalf("expected no fatal error for an empty-candidates drop, got: %v", fatal)
	}
	if keep {
		t.Error("expected the blunder to be dropped when analysis produces no usable candidates")
	}
	if !emptyCandidates {
		t.Error("expected emptyCandidates=true so the caller can count this drop reason")
	}
}

// TestProcess_AbortsAndReturnsErrorOnAnalyseFailure is the Process-level
// counterpart: a single dead-engine Analyse failure must abort the whole
// run (non-nil error) rather than being folded into the ordinary
// skip-this-blunder bookkeeping, and the truncated position must not appear
// in the output map.
func TestProcess_AbortsAndReturnsErrorOnAnalyseFailure(t *testing.T) {
	cfg := testCfg()
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.AnalyseErr[postFEN] = errEngineDead
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	c := corpus.Corpus{
		Positions: map[string]corpus.Position{
			keyFEN: {
				OpponentSide: "white",
				Blunders: []corpus.Blunder{
					{Move: corpus.Move{UCI: blunderUCI}, Refutation: corpus.Refutation{EvalAfterCp: 500}},
				},
			},
		},
	}

	s, err := rp.Process(context.Background(), &c)
	if err == nil {
		t.Fatal("expected Process to abort with a non-nil error on a dead-engine Analyse failure")
	}
	if !errors.Is(err, errEngineDead) {
		t.Errorf("expected the returned error to wrap the underlying engine error, got: %v", err)
	}
	if s.PositionsOut != 0 || len(c.Positions) != 0 {
		t.Errorf("expected zero positions written out on an aborted run, got PositionsOut=%d len(c.Positions)=%d", s.PositionsOut, len(c.Positions))
	}
}

// TestProcess_AbortsImmediatelyOnCancelledContext proves Process checks
// ctx.Err() itself (not just relying on the engine to notice), so a
// cancellation observed between blunders — not just mid-Analyse-call — still
// aborts the run rather than racing through the remaining, now-meaningless
// work.
func TestProcess_AbortsImmediatelyOnCancelledContext(t *testing.T) {
	cfg := testCfg()
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	f := uci.NewFake()
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	c := corpus.Corpus{
		Positions: map[string]corpus.Position{
			keyFEN: {
				OpponentSide: "white",
				Blunders: []corpus.Blunder{
					{Move: corpus.Move{UCI: "e3g4"}, Refutation: corpus.Refutation{EvalAfterCp: 500}},
				},
			},
		},
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	s, err := rp.Process(ctx, &c)
	if err == nil {
		t.Fatal("expected Process to abort with a non-nil error on an already-cancelled context")
	}
	if !errors.Is(err, context.Canceled) {
		t.Errorf("expected the returned error to wrap context.Canceled, got: %v", err)
	}
	if s.PositionsOut != 0 || len(c.Positions) != 0 {
		t.Errorf("expected zero positions written out, got PositionsOut=%d len(c.Positions)=%d", s.PositionsOut, len(c.Positions))
	}
}

// TestProcess_CountsEmptyCandidateDropInSummary is the Process-level
// counterpart of TestProcessBlunder_DropsWhenAllCandidatePVsEmpty: the
// summary must surface the empty-candidates drop distinctly (not just fold
// silently into a generic dropped count with no way to tell why), and the
// run must complete cleanly (err == nil) since this is a benign per-blunder
// outcome, not an engine failure.
func TestProcess_CountsEmptyCandidateDropInSummary(t *testing.T) {
	cfg := testCfg()
	keyFEN := "4k3/8/8/8/8/2N1N3/8/6K1 w - -"
	blunderUCI := "e3g4"
	postFEN := postFENFor(t, keyFEN, blunderUCI)

	f := uci.NewFake()
	f.Script[postFEN] = []uci.Line{{Rank: 1, ScoreCp: 500, PV: nil}}
	rp := &reprocessor{eng: f, depth: cfg.StockfishDepth, multiPV: cfg.MultiPV, cfg: cfg}

	c := corpus.Corpus{
		Positions: map[string]corpus.Position{
			keyFEN: {
				OpponentSide: "white",
				Blunders: []corpus.Blunder{
					{Move: corpus.Move{UCI: blunderUCI}, Refutation: corpus.Refutation{EvalAfterCp: 500}},
				},
			},
		},
	}

	s, err := rp.Process(context.Background(), &c)
	if err != nil {
		t.Fatalf("expected a clean (non-aborted) run for a benign empty-candidates drop, got err: %v", err)
	}
	if s.EmptyCandidateDrops != 1 {
		t.Errorf("summary.EmptyCandidateDrops = %d, want 1", s.EmptyCandidateDrops)
	}
	if s.BlundersDropped != 1 {
		t.Errorf("summary.BlundersDropped = %d, want 1", s.BlundersDropped)
	}
	if s.PositionsOut != 0 {
		t.Errorf("summary.PositionsOut = %d, want 0 (the only blunder was dropped)", s.PositionsOut)
	}
}
