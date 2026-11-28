package main

// Incremental state. The LINE cache holds thousands of files and is rescanned
// on every run; state lets a run skip source files it has already hashed and
// skip media it has already archived, so repeated runs are cheap and never
// duplicate a file in the archive.

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"
)

// sourceRec remembers the result of hashing one cache file, keyed by its
// absolute path. A later run re-hashes only when size or mtime changed.
type sourceRec struct {
	Size  int64  `json:"size"`
	MTime int64  `json:"mtime"` // unix seconds
	Hash  string `json:"hash"`  // sha256 hex of the content
}

// archiveRec is one file in the durable archive, keyed by content hash so the
// same image cached under several names is stored once.
type archiveRec struct {
	Path  string `json:"path"` // archive-relative path, e.g. "2026-11/ab/abcd….jpg"
	Bytes int64  `json:"bytes"`
	Type  string `json:"type"`  // detected label, e.g. "JPEG"
	First string `json:"first"` // RFC3339 time first archived
}

type state struct {
	Version  int                   `json:"version"`
	Updated  string                `json:"updated"`
	Sources  map[string]sourceRec  `json:"sources"`
	Archived map[string]archiveRec `json:"archived"`
}

func newState() *state {
	return &state{Version: 1, Sources: map[string]sourceRec{}, Archived: map[string]archiveRec{}}
}

// loadState reads the state file, returning a fresh state if it does not exist.
func loadState(path string) (*state, error) {
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return newState(), nil
	}
	if err != nil {
		return nil, err
	}
	s := newState()
	if err := json.Unmarshal(b, s); err != nil {
		return nil, err
	}
	if s.Sources == nil {
		s.Sources = map[string]sourceRec{}
	}
	if s.Archived == nil {
		s.Archived = map[string]archiveRec{}
	}
	return s, nil
}

// save writes the state atomically (temp file + rename) so an interrupted run
// cannot leave a half-written index.
func (s *state) save(path string) error {
	s.Updated = time.Now().UTC().Format(time.RFC3339)
	b, err := json.MarshalIndent(s, "", " ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
