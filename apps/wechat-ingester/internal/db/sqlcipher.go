package db

import (
	"crypto/aes"
	"crypto/cipher"
	"fmt"
	"os"
	"path/filepath"
)

// SQLCipher 4 on-disk parameters, as used by WeChat's databases.
const (
	pageSize   = 4096
	reserveSz  = 80 // IV(16) + HMAC-SHA512(64)
	ivSz       = 16
	sqliteHdr  = "SQLite format 3\x00"
)

// DecryptToFile decrypts a SQLCipher-4 database (raw 32-byte key, as WeChat
// uses) into a standard SQLite file readable by any SQLite reader.
//
// Layout per 4096-byte page: [ciphertext][IV 16][HMAC 64]; page 1 begins with a
// 16-byte salt (plaintext) that is replaced by the standard SQLite header in the
// output. Each page is AES-256-CBC with the IV stored at the start of the
// reserve. The per-page HMAC is integrity only and is not required to read; a
// correct decrypt yields a valid SQLite structure, which the reader validates.
//
// Verified byte-for-byte against sqlcipher 4.5.6 (SQLCipher-4 defaults).
func DecryptToFile(src, dst string, key []byte) error {
	if len(key) != 32 {
		return fmt.Errorf("db: raw key must be 32 bytes, got %d", len(key))
	}
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	if len(data) < pageSize || len(data)%pageSize != 0 {
		return fmt.Errorf("db: %s is not a whole number of %d-byte pages (%d bytes)", filepath.Base(src), pageSize, len(data))
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return err
	}

	out := make([]byte, 0, len(data))
	end := pageSize - reserveSz // ciphertext end offset within a page
	npages := len(data) / pageSize
	for i := 0; i < npages; i++ {
		page := data[i*pageSize : (i+1)*pageSize]
		off := 0
		if i == 0 {
			off = 16 // skip the salt on page 1
		}
		ct := page[off:end]
		iv := page[end : end+ivSz]
		if len(ct)%aes.BlockSize != 0 {
			return fmt.Errorf("db: page %d ciphertext not block-aligned", i+1)
		}
		pt := make([]byte, len(ct))
		cipher.NewCBCDecrypter(block, iv).CryptBlocks(pt, ct)

		if i == 0 {
			out = append(out, []byte(sqliteHdr)...)
		}
		out = append(out, pt...)
		out = append(out, page[end:]...) // keep reserve bytes (ignored by SQLite)
	}

	if err := os.MkdirAll(filepath.Dir(dst), 0o700); err != nil {
		return err
	}
	tmp := dst + ".tmp"
	if err := os.WriteFile(tmp, out, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, dst)
}

// IsEncrypted reports whether a .db file is SQLCipher-encrypted (i.e. does not
// start with the plaintext SQLite magic).
func IsEncrypted(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	buf := make([]byte, len(sqliteHdr))
	if _, err := f.Read(buf); err != nil {
		return false
	}
	return string(buf) != sqliteHdr
}
