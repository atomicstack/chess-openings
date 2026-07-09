package uci

import "context"

var _ Engine = (*Fake)(nil)

// Fake returns canned analysis keyed by FEN; used by stockfish/maia unit tests.
type Fake struct {
	Options    map[string]string
	Script     map[string][]Line   // fen -> ranked lines, for Analyse
	RawScript  map[string][]string // fen -> canned raw engine lines, for RawGo
	AnalyseErr map[string]error    // fen -> error to return from Analyse instead of Script[fen]
}

func NewFake() *Fake {
	return &Fake{
		Options:    map[string]string{},
		Script:     map[string][]Line{},
		RawScript:  map[string][]string{},
		AnalyseErr: map[string]error{},
	}
}

func (f *Fake) SetOption(name, value string) error { f.Options[name] = value; return nil }
func (f *Fake) IsReady() error                     { return nil }

// Analyse returns the scripted error for fen (if any) instead of its
// scripted lines, so callers can exercise a dead/cancelled-engine path
// (e.g. context.Canceled, or a plain "broken pipe"-style error) without
// booting a real Stockfish process.
func (f *Fake) Analyse(_ context.Context, fen string, _, _ int) ([]Line, error) {
	if err, ok := f.AnalyseErr[fen]; ok {
		return nil, err
	}
	return f.Script[fen], nil
}
func (f *Fake) RawGo(_ context.Context, fen, _ string) ([]string, error) {
	return f.RawScript[fen], nil
}
