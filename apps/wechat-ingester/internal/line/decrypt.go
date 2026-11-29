package line

// Decrypt LINE's files out of an ENCRYPTED iOS (Finder) backup, in Go, so the
// Full-Disk-Access-granted wci binary can read the protected MobileSync backup
// unattended (a scheduled Python decryptor would be blocked by TCC). This is a
// faithful port of scripts/line_backup_decrypt.py: it implements the standard
// iOS encrypted-backup scheme (keybag class keys via double PBKDF2 + RFC 3394
// unwrap, ManifestKey → AES-CBC Manifest.db, then per-file EncryptionKey →
// AES-CBC file). Only the com.linecorp.line domain's SQLite DBs and message
// thumbnails are written out; nothing else is touched.

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/pbkdf2"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"howett.net/plist"
)

// DecryptBackup reads the encrypted backup at backupDir, using the password in
// passwordFile, and writes the decrypted LINE SQLite DBs into outDir and the
// message thumbnails into outDir/thumbs (flattened to <ZID>.thumb). It returns
// the number of LINE-domain files seen in the backup.
func DecryptBackup(backupDir, passwordFile, outDir string) (int, error) {
	pwRaw, err := os.ReadFile(passwordFile)
	if err != nil {
		return 0, err
	}
	password := []byte(strings.TrimRight(string(pwRaw), "\r\n"))

	var mani struct {
		IsEncrypted  bool   `plist:"IsEncrypted"`
		BackupKeyBag []byte `plist:"BackupKeyBag"`
		ManifestKey  []byte `plist:"ManifestKey"`
	}
	manifestPlist, err := os.ReadFile(filepath.Join(backupDir, "Manifest.plist"))
	if err != nil {
		return 0, err
	}
	if _, err := plist.Unmarshal(manifestPlist, &mani); err != nil {
		return 0, fmt.Errorf("line decrypt: Manifest.plist: %w", err)
	}
	if !mani.IsEncrypted {
		return 0, errors.New("line decrypt: backup is not encrypted")
	}

	kb := parseKeybag(mani.BackupKeyBag)
	classKeys, err := deriveClassKeys(kb, password)
	if err != nil {
		return 0, err
	}
	mkey, err := unwrapByClass(classKeys, mani.ManifestKey)
	if err != nil {
		return 0, fmt.Errorf("line decrypt: ManifestKey (wrong password?): %w", err)
	}
	encDB, err := os.ReadFile(filepath.Join(backupDir, "Manifest.db"))
	if err != nil {
		return 0, err
	}
	decDB, err := decryptCBC(mkey, encDB)
	if err != nil {
		return 0, fmt.Errorf("line decrypt: Manifest.db: %w", err)
	}

	tmp, err := os.MkdirTemp("", "line-manifest-*")
	if err != nil {
		return 0, err
	}
	defer os.RemoveAll(tmp)
	mdbPath := filepath.Join(tmp, "Manifest.db")
	if err := os.WriteFile(mdbPath, decDB, 0o600); err != nil {
		return 0, err
	}
	// hex(file) pulls the bplist BLOB out as text so sqlite3 -json stays valid.
	rows, err := sqlRows(mdbPath,
		"select fileID, coalesce(relativePath,'') relativePath, hex(file) filehex "+
			"from Files where domain like '%linecorp.line%' and flags=1 order by relativePath;")
	if err != nil {
		return 0, err
	}

	if err := os.MkdirAll(filepath.Join(outDir, "thumbs"), 0o755); err != nil {
		return 0, err
	}
	for _, r := range rows {
		rel := str(r["relativePath"])
		fileID := str(r["fileID"])
		isDB := strings.HasSuffix(rel, ".sqlite") || strings.HasSuffix(rel, ".sqlite-wal") || strings.HasSuffix(rel, ".sqlite-shm")
		isThumb := strings.Contains(rel, "Message Thumbnails/") && strings.HasSuffix(rel, ".thumb")
		if !isDB && !isThumb {
			continue
		}
		fileBlob, err := hex.DecodeString(str(r["filehex"]))
		if err != nil {
			return 0, err
		}
		key, size, err := fileEncKey(classKeys, fileBlob)
		if err != nil {
			return 0, fmt.Errorf("line decrypt: %s: %w", rel, err)
		}
		if len(fileID) < 2 {
			continue
		}
		enc, err := os.ReadFile(filepath.Join(backupDir, fileID[:2], fileID))
		if err != nil {
			return 0, err
		}
		data, err := decryptCBC(key, enc)
		if err != nil {
			return 0, fmt.Errorf("line decrypt: %s: %w", rel, err)
		}
		if size >= 0 && int64(len(data)) > size {
			data = data[:size]
		}
		if isThumb {
			if err := os.WriteFile(filepath.Join(outDir, "thumbs", filepath.Base(rel)), data, 0o600); err != nil {
				return 0, err
			}
			continue
		}
		if err := os.WriteFile(filepath.Join(outDir, strings.ReplaceAll(rel, "/", "__")), data, 0o600); err != nil {
			return 0, err
		}
	}
	return len(rows), nil
}

// keybag holds the backup keybag fields the class-key derivation needs.
type keybag struct {
	salt, dpsl []byte
	iter, dpic uint32
	classWPKY  map[uint32][]byte
	classWrap  map[uint32]uint32
}

// parseKeybag walks the keybag's big-endian TLV stream. The global attributes
// come before the first CLAS; after it, WRAP/WPKY belong to the current class.
func parseKeybag(blob []byte) keybag {
	kb := keybag{classWPKY: map[uint32][]byte{}, classWrap: map[uint32]uint32{}}
	var cur uint32
	inClass := false
	for i := 0; i+8 <= len(blob); {
		tag := string(blob[i : i+4])
		ln := int(binary.BigEndian.Uint32(blob[i+4 : i+8]))
		if i+8+ln > len(blob) {
			break
		}
		val := blob[i+8 : i+8+ln]
		i += 8 + ln
		switch tag {
		case "SALT":
			kb.salt = val
		case "ITER":
			kb.iter = be32(val)
		case "DPSL":
			kb.dpsl = val
		case "DPIC":
			kb.dpic = be32(val)
		case "CLAS":
			cur = be32(val)
			inClass = true
		case "WRAP":
			if inClass {
				kb.classWrap[cur] = be32(val)
			}
		case "WPKY":
			if inClass {
				kb.classWPKY[cur] = val
			}
		}
	}
	return kb
}

func be32(b []byte) uint32 {
	if len(b) < 4 {
		return 0
	}
	return binary.BigEndian.Uint32(b)
}

// deriveClassKeys turns the password into the per-class file keys: the first
// PBKDF2 (SHA-256) mixes the device-local DPSL salt, the second (SHA-1) yields
// the KEK that unwraps each passcode-wrapped class key (WRAP flag bit 2).
func deriveClassKeys(kb keybag, password []byte) (map[uint32][]byte, error) {
	first := password
	if len(kb.dpsl) > 0 && kb.dpic > 0 {
		k, err := pbkdf2.Key(sha256.New, string(password), kb.dpsl, int(kb.dpic), 32)
		if err != nil {
			return nil, err
		}
		first = k
	}
	kek, err := pbkdf2.Key(sha1.New, string(first), kb.salt, int(kb.iter), 32)
	if err != nil {
		return nil, err
	}
	keys := map[uint32][]byte{}
	for cls, wpky := range kb.classWPKY {
		if len(wpky) == 0 || kb.classWrap[cls]&2 == 0 {
			continue
		}
		if k, err := aesUnwrap(kek, wpky); err == nil {
			keys[cls] = k
		}
	}
	return keys, nil
}

// unwrapByClass reads the leading little-endian class id from a wrapped key and
// unwraps the remainder with that class's key.
func unwrapByClass(classKeys map[uint32][]byte, wrapped []byte) ([]byte, error) {
	if len(wrapped) < 4 {
		return nil, errors.New("short wrapped key")
	}
	cls := binary.LittleEndian.Uint32(wrapped[:4])
	ck, ok := classKeys[cls]
	if !ok {
		return nil, fmt.Errorf("class key %d missing", cls)
	}
	return aesUnwrap(ck, wrapped[4:])
}

// aesUnwrap is the RFC 3394 AES key unwrap.
func aesUnwrap(kek, wrapped []byte) ([]byte, error) {
	if len(wrapped)%8 != 0 || len(wrapped) < 16 {
		return nil, errors.New("bad wrapped-key length")
	}
	n := len(wrapped)/8 - 1
	r := make([][]byte, n+1)
	for i := 0; i < n; i++ {
		r[i+1] = append([]byte(nil), wrapped[8*(i+1):8*(i+2)]...)
	}
	a := binary.BigEndian.Uint64(wrapped[:8])
	block, err := aes.NewCipher(kek)
	if err != nil {
		return nil, err
	}
	buf := make([]byte, 16)
	for j := 5; j >= 0; j-- {
		for i := n; i >= 1; i-- {
			binary.BigEndian.PutUint64(buf[:8], a^uint64(n*j+i))
			copy(buf[8:], r[i])
			block.Decrypt(buf, buf)
			a = binary.BigEndian.Uint64(buf[:8])
			copy(r[i], buf[8:])
		}
	}
	if a != 0xa6a6a6a6a6a6a6a6 {
		return nil, errors.New("key unwrap failed (wrong password?)")
	}
	out := make([]byte, 0, n*8)
	for i := 1; i <= n; i++ {
		out = append(out, r[i]...)
	}
	return out, nil
}

// decryptCBC decrypts AES-CBC with a zero IV (as iOS backups use).
func decryptCBC(key, data []byte) ([]byte, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	if len(data)%aes.BlockSize != 0 {
		data = data[:len(data)-len(data)%aes.BlockSize]
	}
	out := make([]byte, len(data))
	cipher.NewCBCDecrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(out, data)
	return out, nil
}

// fileEncKey parses a Files.file NSKeyedArchiver blob and returns the file's
// unwrapped AES key and its real (unpadded) size.
func fileEncKey(classKeys map[uint32][]byte, fileBlob []byte) ([]byte, int64, error) {
	var root map[string]interface{}
	if _, err := plist.Unmarshal(fileBlob, &root); err != nil {
		return nil, 0, err
	}
	objs, _ := root["$objects"].([]interface{})
	top, _ := root["$top"].(map[string]interface{})
	rootIdx, ok := uidIndex(top["root"])
	if !ok || rootIdx >= len(objs) {
		return nil, 0, errors.New("file plist: no root")
	}
	topObj, _ := objs[rootIdx].(map[string]interface{})
	size := toInt64(topObj["Size"])
	ekIdx, ok := uidIndex(topObj["EncryptionKey"])
	if !ok || ekIdx >= len(objs) {
		return nil, 0, errors.New("file plist: no EncryptionKey")
	}
	ekObj, _ := objs[ekIdx].(map[string]interface{})
	ek, _ := ekObj["NS.data"].([]byte)
	if len(ek) < 4 {
		return nil, 0, errors.New("file plist: short EncryptionKey")
	}
	key, err := unwrapByClass(classKeys, ek)
	return key, size, err
}

// uidIndex extracts the integer index from a plist UID reference.
func uidIndex(v interface{}) (int, bool) {
	if u, ok := v.(plist.UID); ok {
		return int(u), true
	}
	return 0, false
}

func toInt64(v interface{}) int64 {
	switch t := v.(type) {
	case uint64:
		return int64(t)
	case int64:
		return t
	case int:
		return int64(t)
	case uint:
		return int64(t)
	default:
		return -1
	}
}
