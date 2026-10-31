// Package state persists per-run progress so repeated ingests are incremental.
package state

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// HighWater records the last processed sequence per source key (typically a
// db-file + table), so the next run reads only newer rows.
type HighWater struct {
	Account   string           `json:"account"`
	Version   string           `json:"wechat_version"`
	UpdatedAt time.Time        `json:"updated_at"`
	Seqs      map[string]int64 `json:"seqs"`

	path string
	mu   sync.Mutex
}

// Load reads the high-water file at path, or returns an empty tracker if none
// exists yet.
func Load(path, account, version string) (*HighWater, error) {
	hw := &HighWater{
		Account: account,
		Version: version,
		Seqs:    map[string]int64{},
		path:    path,
	}
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return hw, nil
	}
	if err != nil {
		return nil, fmt.Errorf("state: reading %q: %w", path, err)
	}
	if err := json.Unmarshal(b, hw); err != nil {
		return nil, fmt.Errorf("state: parsing %q: %w", path, err)
	}
	if hw.Seqs == nil {
		hw.Seqs = map[string]int64{}
	}
	hw.path = path
	return hw, nil
}

// Get returns the last processed sequence for a key (0 if unseen).
func (h *HighWater) Get(key string) int64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.Seqs[key]
}

// Advance raises the stored sequence for key to seq if it is higher.
func (h *HighWater) Advance(key string, seq int64) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if seq > h.Seqs[key] {
		h.Seqs[key] = seq
	}
}

// Save atomically writes the tracker back to disk.
func (h *HighWater) Save() error {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.UpdatedAt = time.Now()
	b, err := json.MarshalIndent(h, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(h.path), 0o700); err != nil {
		return err
	}
	tmp := h.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, h.path)
}
