package config

import (
	"os"
	"testing"
)

func writeFile(p, s string) error { return os.WriteFile(p, []byte(s), 0o644) }

func TestLoad_DefaultsWhenNoJSONOrFlags(t *testing.T) {
	c, err := Load(Flags{}, "")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if c.Workers <= 0 {
		t.Errorf("workers should default > 0, got %d", c.Workers)
	}
	if c.MaxBlundersPerPosition != 5 {
		t.Errorf("maxBlunders default = %d, want 5", c.MaxBlundersPerPosition)
	}
	if c.MultiPV < 1 {
		t.Errorf("multiPV default = %d, want >= 1", c.MultiPV)
	}
}

func TestLoad_FlagOverridesJSON(t *testing.T) {
	dir := t.TempDir()
	p := dir + "/c.json"
	if err := writeFile(p, `{"workers": 2, "stockfishDepth": 18}`); err != nil {
		t.Fatal(err)
	}
	w := 7
	c, err := Load(Flags{Workers: &w}, p)
	if err != nil {
		t.Fatal(err)
	}
	if c.Workers != 7 {
		t.Errorf("flag should override json: got workers=%d, want 7", c.Workers)
	}
	if c.StockfishDepth != 18 {
		t.Errorf("json value lost: got depth=%d, want 18", c.StockfishDepth)
	}
}

func TestLoad_WorkersClampedToOne(t *testing.T) {
	// Test path 1: JSON config with workers=0 and no flag override
	dir := t.TempDir()
	p := dir + "/c.json"
	if err := writeFile(p, `{"workers": 0}`); err != nil {
		t.Fatal(err)
	}
	c, err := Load(Flags{}, p)
	if err != nil {
		t.Fatal(err)
	}
	if c.Workers != 1 {
		t.Errorf("workers=0 in json should clamp to 1, got %d", c.Workers)
	}

	// Test path 2: negative flag override
	w := -3
	c, err = Load(Flags{Workers: &w}, "")
	if err != nil {
		t.Fatal(err)
	}
	if c.Workers != 1 {
		t.Errorf("negative workers flag should clamp to 1, got %d", c.Workers)
	}
}

func TestLoad_StockfishVersionDefaultsEmpty(t *testing.T) {
	c := Default()
	if c.StockfishVersion != "" {
		t.Errorf("stockfishVersion default should be empty, got %q", c.StockfishVersion)
	}
}

func TestLoad_MinRewardCpDefaults250(t *testing.T) {
	c := Default()
	if c.MinRewardCp != 250 {
		t.Errorf("minRewardCp default = %d, want 250", c.MinRewardCp)
	}
}

func TestLoad_MinRewardCpFromJSON(t *testing.T) {
	dir := t.TempDir()
	p := dir + "/c.json"
	if err := writeFile(p, `{"minRewardCp": 400}`); err != nil {
		t.Fatal(err)
	}
	c, err := Load(Flags{}, p)
	if err != nil {
		t.Fatal(err)
	}
	if c.MinRewardCp != 400 {
		t.Errorf("minRewardCp from json: got %d, want 400", c.MinRewardCp)
	}
}

func TestLoad_StockfishVersionFromJSON(t *testing.T) {
	dir := t.TempDir()
	p := dir + "/c.json"
	if err := writeFile(p, `{"stockfishVersion": "Stockfish 17"}`); err != nil {
		t.Fatal(err)
	}
	c, err := Load(Flags{}, p)
	if err != nil {
		t.Fatal(err)
	}
	if c.StockfishVersion != "Stockfish 17" {
		t.Errorf("stockfishVersion from json: got %q, want %q", c.StockfishVersion, "Stockfish 17")
	}
}
