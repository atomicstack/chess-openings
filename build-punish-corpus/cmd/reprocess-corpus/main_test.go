package main

import (
	"errors"
	"testing"
)

// TestOutputForResult_CleanRunWritesToOut proves a clean (procErr == nil)
// run writes straight to the requested output path and exits 0 — the
// existing, pre-hardening behavior for a normal pass.
func TestOutputForResult_CleanRunWritesToOut(t *testing.T) {
	path, exitCode := outputForResult("punish-corpus.json", nil)
	if path != "punish-corpus.json" {
		t.Errorf("path = %q, want %q", path, "punish-corpus.json")
	}
	if exitCode != 0 {
		t.Errorf("exitCode = %d, want 0", exitCode)
	}
}

// TestOutputForResult_AbortedRunWritesPartialAndNonZeroExit is the core
// regression test for the CRITICAL finding: an aborted run (dead/cancelled
// engine) must NEVER be written to the same path as a clean run — that
// would silently clobber a good prior corpus with a truncated one and still
// exit as if nothing went wrong. Instead it must land on a clearly-marked
// sibling path and the process must exit non-zero so an unattended
// overnight run (or a wrapping script) can detect the failure.
func TestOutputForResult_AbortedRunWritesPartialAndNonZeroExit(t *testing.T) {
	abortErr := errors.New("reprocess aborted at position ...: engine analyse ...: broken pipe")
	path, exitCode := outputForResult("punish-corpus.json", abortErr)
	if path == "punish-corpus.json" {
		t.Fatal("expected an aborted run to NOT write to the same path as a clean run (would clobber a good prior corpus)")
	}
	if path != "punish-corpus.json.partial" {
		t.Errorf("path = %q, want %q", path, "punish-corpus.json.partial")
	}
	if exitCode == 0 {
		t.Error("expected a non-zero exit code for an aborted run")
	}
}
