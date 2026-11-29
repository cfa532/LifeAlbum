package line

// Incremental state shared by the local archive and the node push. The LINE
// cache holds thousands of files and is rescanned on every run; state lets a
// run skip source files it has already hashed and media it has already handled
// (copied locally, or pushed to the node), so repeated runs are cheap and never
// duplicate work.

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"
)

// SourceRec remembers the result of hashing one cache file, keyed by its
// absolute path. A later run re-hashes only when size or mtime changed.
type SourceRec struct {
	Size  int64  `json:"size"`
	MTime int64  `json:"mtime"`          // unix seconds
	Hash  string `json:"hash"`           // sha256 hex of the content
	Keep  bool   `json:"keep"`           // true for real photos/videos/audio
	Type  string `json:"type,omitempty"` // detected label, e.g. "JPEG"
	Ext   string `json:"ext,omitempty"`  // archive extension, e.g. ".jpg"
}

// ArchiveRec is one handled media file, keyed by content hash so the same image
// cached under several names is handled once.
type ArchiveRec struct {
	Path  string `json:"path"` // where it landed (archive-relative, or the node target)
	Bytes int64  `json:"bytes"`
	Type  string `json:"type"`  // detected label, e.g. "JPEG"
	First string `json:"first"` // RFC3339 time first handled
}

// State is the on-disk index. Sources avoids re-hashing unchanged files;
// Archived records what has already been handled so it is never redone.
type State struct {
	Version  int                   `json:"version"`
	Updated  string                `json:"updated"`
	Sources  map[string]SourceRec  `json:"sources"`
	Archived map[string]ArchiveRec `json:"archived"`
}

func NewState() *State {
	return &State{Version: 1, Sources: map[string]SourceRec{}, Archived: map[string]ArchiveRec{}}
}

// LoadState reads the state file, returning a fresh state if it does not exist.
func LoadState(path string) (*State, error) {
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return NewState(), nil
	}
	if err != nil {
		return nil, err
	}
	s := NewState()
	if err := json.Unmarshal(b, s); err != nil {
		return nil, err
	}
	if s.Sources == nil {
		s.Sources = map[string]SourceRec{}
	}
	if s.Archived == nil {
		s.Archived = map[string]ArchiveRec{}
	}
	return s, nil
}

// Save writes the state atomically (temp file + rename) so an interrupted run
// cannot leave a half-written index.
func (s *State) Save(path string) error {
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
