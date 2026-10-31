// Package db reads an account's decrypted WeChat databases.
//
// WeChat 4.x stores chats in SQLCipher 4 databases (4096-byte pages, per-DB
// salt from the header, HMAC-verified pages). Opening them needs the account
// key (see package key). To avoid touching live files while WeChat runs, the
// caller copies the .db plus its -wal/-shm siblings to a temp dir and opens the
// copy read-only.
//
// The concrete SQLCipher driver is isolated behind OpenEncrypted so the choice
// (a cgo SQLCipher driver, or a pure-Go SQLCipher-compatible reader) can be
// made without disturbing the rest of the pipeline. The schema-specific
// queries are finalized against the live databases on first decrypt.
package db

import (
	"errors"

	"wechat-ingester/internal/model"
)

// ErrDriverNotWired is returned until a SQLCipher driver is selected and the
// 4.x schema queries are pinned.
var ErrDriverNotWired = errors.New("db: SQLCipher driver/schema not yet wired (finalize on first decrypt)")

// Store is a read-only view over one account's decrypted databases.
type Store interface {
	// Contacts returns all contacts/rooms, for resolving usernames to names.
	Contacts() ([]model.Contact, error)

	// MessagesSince returns messages whose sort sequence exceeds the per-source
	// high-water marks in `since`, up to `limit`, oldest first. The returned
	// map carries the advanced high-water marks to persist after the batch is
	// archived.
	MessagesSince(since map[string]int64, limit int) (msgs []model.Message, advanced map[string]int64, err error)

	Close() error
}

// Options configures how databases are opened.
type Options struct {
	// DBDir is the account's db_storage directory.
	DBDir string
	// Key is the SQLCipher key bytes.
	Key []byte
	// WorkDir is a writable temp dir for read-only copies of the live DBs.
	WorkDir string
}

// OpenEncrypted opens an account's databases for reading. It is wired to a
// SQLCipher driver on first decrypt; until then it reports ErrDriverNotWired so
// the surrounding pipeline, media handling, and archive format can be developed
// and tested independently.
func OpenEncrypted(opts Options) (Store, error) {
	return nil, ErrDriverNotWired
}
