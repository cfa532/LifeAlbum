// Package db reads an account's decrypted WeChat databases.
//
// WeChat 4.x stores chats in SQLCipher 4 databases (4096-byte pages, raw
// 32-byte key, per-DB salt in the header, AES-256-CBC, HMAC-SHA512). This
// package decrypts them to plaintext SQLite (see DecryptToFile) in a temp work
// dir and reads them with the SQLite CLI (see queryJSON) to avoid a cgo/driver
// dependency. To avoid touching live files while WeChat runs, the caller should
// decrypt copies of the .db plus their -wal/-shm siblings.
package db

import (
	"errors"
	"fmt"
	"path/filepath"
	"strings"

	"wechat-ingester/internal/model"
)

// ErrSchemaPending marks message/contact extraction that is finalized once the
// real WeChat 4.x schema is confirmed with `inspect` against a decrypted DB.
var ErrSchemaPending = errors.New("db: message/contact queries pending real-schema confirmation — run `wechat-ingester inspect` on a decrypted DB")

// Store is a read-only view over one account's decrypted databases.
type Store interface {
	Contacts() ([]model.Contact, error)
	MessagesSince(since map[string]int64, limit int) (msgs []model.Message, advanced map[string]int64, err error)
	Close() error
}

// Options configures how databases are opened.
type Options struct {
	DBDir   string // the account's db_storage directory
	Key     []byte // SQLCipher raw key (32 bytes)
	WorkDir string // writable temp dir for decrypted copies
}

// messageDBs are the databases this pipeline reads, by logical name.
var messageDBs = map[string]string{
	"message":     "message/message_0.db",
	"biz_message": "message/biz_message_0.db",
	"contact":     "contact/contact.db",
}

// store is a CLI-backed Store over decrypted plaintext databases.
type store struct {
	plain map[string]string // logical name -> decrypted file path
}

// OpenEncrypted decrypts the account's databases into WorkDir and returns a
// Store backed by them.
func OpenEncrypted(opts Options) (Store, error) {
	if len(opts.Key) != 32 {
		return nil, fmt.Errorf("db: need a 32-byte key (got %d) — acquire it with the key step", len(opts.Key))
	}
	s := &store{plain: map[string]string{}}
	for name, rel := range messageDBs {
		src := filepath.Join(opts.DBDir, filepath.FromSlash(rel))
		dst := filepath.Join(opts.WorkDir, strings.ReplaceAll(rel, "/", "_"))
		if err := DecryptToFile(src, dst, opts.Key); err != nil {
			return nil, fmt.Errorf("db: decrypting %s: %w", rel, err)
		}
		s.plain[name] = dst
	}
	return s, nil
}

func (s *store) Close() error { return nil }

// Contacts is finalized once the contact.db schema is confirmed via inspect.
func (s *store) Contacts() ([]model.Contact, error) {
	return nil, ErrSchemaPending
}

// MessagesSince is finalized once the message schema is confirmed via inspect.
func (s *store) MessagesSince(since map[string]int64, limit int) ([]model.Message, map[string]int64, error) {
	return nil, nil, ErrSchemaPending
}

// TableReport is a schema summary for one database.
type TableReport struct {
	DB     string
	Tables []TableInfo
}

// TableInfo is one table's name, DDL, row count, and sampled columns.
type TableInfo struct {
	Name    string
	SQL     string
	Rows    int64
	Columns []string
}

// Inspect decrypts the account's databases and reports their schema: table
// names, DDL, row counts, and columns. This is what confirms the real WeChat
// 4.x layout so Contacts/MessagesSince can be finalized.
func Inspect(opts Options) ([]TableReport, error) {
	if len(opts.Key) != 32 {
		return nil, fmt.Errorf("db: need a 32-byte key (got %d)", len(opts.Key))
	}
	var reports []TableReport
	for name, rel := range messageDBs {
		src := filepath.Join(opts.DBDir, filepath.FromSlash(rel))
		dst := filepath.Join(opts.WorkDir, strings.ReplaceAll(rel, "/", "_"))
		if err := DecryptToFile(src, dst, opts.Key); err != nil {
			return nil, fmt.Errorf("db: decrypting %s: %w", rel, err)
		}
		rep := TableReport{DB: name}
		tables, err := queryJSON(dst, "SELECT name, sql FROM sqlite_master WHERE type='table' ORDER BY name;")
		if err != nil {
			return nil, err
		}
		for _, t := range tables {
			tn, _ := t["name"].(string)
			ddl, _ := t["sql"].(string)
			info := TableInfo{Name: tn, SQL: ddl}
			if cnt, err := queryJSON(dst, fmt.Sprintf("SELECT count(*) AS n FROM %q;", tn)); err == nil && len(cnt) == 1 {
				if n, ok := cnt[0]["n"].(float64); ok {
					info.Rows = int64(n)
				}
			}
			if cols, err := queryJSON(dst, fmt.Sprintf("SELECT name FROM pragma_table_info(%q);", tn)); err == nil {
				for _, c := range cols {
					if cn, ok := c["name"].(string); ok {
						info.Columns = append(info.Columns, cn)
					}
				}
			}
			rep.Tables = append(rep.Tables, info)
		}
		reports = append(reports, rep)
	}
	return reports, nil
}
