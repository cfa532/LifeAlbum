// Package key acquires and caches the SQLCipher key for a WeChat account.
//
// The raw database key exists only in the running WeChat process on the local
// machine; it is obtained there by a purpose-built local helper (chatlog) and
// then cached so most ingester runs need not repeat that step. The key rotates
// when the user re-logs-in or migrates, at which point a decrypt fails and the
// key is re-acquired.
package key

import (
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// Provider yields the SQLCipher key bytes for an account.
type Provider interface {
	Key(account string) ([]byte, error)
}

// cacheEntry is one stored key.
type cacheEntry struct {
	KeyHex    string    `json:"key_hex"`
	StoredAt  time.Time `json:"stored_at"`
	Version   string    `json:"wechat_version,omitempty"`
}

// FileStore caches keys in a 0600 JSON file under a private directory. This is
// the portable fallback; a native secure store (macOS Keychain / Windows DPAPI)
// can replace it behind the same Provider interface.
//
// SECURITY NOTE: the key decrypts all of the account's chats. The cache file is
// mode 0600 in a 0700 directory; prefer the OS secure store for anything beyond
// a single-user machine.
type FileStore struct {
	path    string
	acquire Provider // used on a cache miss
}

// NewFileStore caches at <dir>/keys.json and falls back to acquire on a miss.
func NewFileStore(dir string, acquire Provider) *FileStore {
	return &FileStore{path: filepath.Join(dir, "keys.json"), acquire: acquire}
}

// Key returns a cached key or acquires, caches, and returns a fresh one.
func (s *FileStore) Key(account string) ([]byte, error) {
	if k, err := s.load(account); err == nil && len(k) > 0 {
		return k, nil
	}
	if s.acquire == nil {
		return nil, fmt.Errorf("key: no cached key for %q and no acquirer configured", account)
	}
	k, err := s.acquire.Key(account)
	if err != nil {
		return nil, err
	}
	if err := s.save(account, k); err != nil {
		// Non-fatal: we still have the key for this run.
		fmt.Fprintf(os.Stderr, "key: warning: could not cache key: %v\n", err)
	}
	return k, nil
}

// Invalidate drops a cached key (call after a decrypt fails, to force
// re-acquisition on the next Key call).
func (s *FileStore) Invalidate(account string) error {
	m, err := s.readAll()
	if err != nil {
		return err
	}
	delete(m, account)
	return s.writeAll(m)
}

func (s *FileStore) load(account string) ([]byte, error) {
	m, err := s.readAll()
	if err != nil {
		return nil, err
	}
	e, ok := m[account]
	if !ok {
		return nil, fmt.Errorf("key: miss")
	}
	return hex.DecodeString(e.KeyHex)
}

func (s *FileStore) save(account string, k []byte) error {
	m, err := s.readAll()
	if err != nil {
		m = map[string]cacheEntry{}
	}
	m[account] = cacheEntry{KeyHex: hex.EncodeToString(k), StoredAt: time.Now()}
	return s.writeAll(m)
}

func (s *FileStore) readAll() (map[string]cacheEntry, error) {
	b, err := os.ReadFile(s.path)
	if os.IsNotExist(err) {
		return map[string]cacheEntry{}, nil
	}
	if err != nil {
		return nil, err
	}
	m := map[string]cacheEntry{}
	if err := json.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	return m, nil
}

func (s *FileStore) writeAll(m map[string]cacheEntry) error {
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return err
	}
	b, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}
