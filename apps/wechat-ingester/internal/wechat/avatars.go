package wechat

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"os"
	"path/filepath"
	"strings"

	"wechat-ingester/internal/db"
)

const maxAvatarBytes = 128 * 1024

// Avatars are optional: a missing cache/key must not prevent chat text backup.
// Never fetch contact URLs from Tencent or publish plaintext avatar objects.
func loadAvatars(dbDir, contactDB, work string, keys map[string][]byte, users []string) map[string][]byte {
	result := make(map[string][]byte)
	remaining := 8 * 1024 * 1024
	keep := func(user string, data []byte) {
		if len(result[user]) > 0 || len(data) == 0 || len(data) > maxAvatarBytes || len(data) > remaining {
			return
		}
		cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
		if err != nil || cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > 1024 || cfg.Height > 1024 {
			return
		}
		result[user] = data
		remaining -= len(data)
	}
	src := filepath.Join(dbDir, "head_image", "head_image.db")
	dst := filepath.Join(work, "head_image.db")
	if _, err := os.Stat(src); err == nil {
		if err := decryptWithMap(src, dst, keys); err == nil {
			for start := 0; start < len(users); start += 32 {
				end := min(start+32, len(users))
				quoted := make([]string, 0, end-start)
				for _, user := range users[start:end] {
					quoted = append(quoted, "'"+strings.ReplaceAll(user, "'", "''")+"'")
				}
				rows, err := db.Query(dst, "SELECT username, hex(image_buffer) AS image FROM head_image WHERE username IN ("+strings.Join(quoted, ",")+") AND length(image_buffer) BETWEEN 1 AND 131072 ORDER BY update_time DESC")
				if err != nil {
					fmt.Fprintln(os.Stderr, "WeChat avatar database could not be read; continuing with available local images.")
					break
				}
				for _, row := range rows {
					if data, err := hex.DecodeString(str(row["image"])); err == nil {
						keep(str(row["username"]), data)
					}
				}
			}
		} else {
			fmt.Fprintln(os.Stderr, "WeChat avatar database has no usable saved key; trying the local avatar cache.")
		}
	}
	// Some clients retain plaintext cache files named by the contact's image MD5.
	// Match only known contact hashes inside this account's own cache directory.
	rows, err := db.Query(contactDB, "SELECT username, head_img_md5 FROM contact WHERE head_img_md5 IS NOT NULL AND head_img_md5 != ''")
	if err != nil {
		return result
	}
	wanted := make(map[string]bool, len(users))
	for _, user := range users {
		wanted[user] = true
	}
	cache := filepath.Join(filepath.Dir(dbDir), "temp", "head_image")
	for _, row := range rows {
		user, hash := str(row["username"]), str(row["head_img_md5"])
		if !wanted[user] || len(result[user]) > 0 || len(hash) != 32 {
			continue
		}
		if _, err := hex.DecodeString(hash); err != nil {
			continue
		}
		for _, ext := range []string{"", ".jpg", ".png"} {
			p := filepath.Join(cache, hash+ext)
			info, err := os.Lstat(p)
			if err != nil || !info.Mode().IsRegular() || info.Size() > maxAvatarBytes {
				continue
			}
			if data, err := os.ReadFile(p); err == nil {
				keep(user, data)
			}
			if len(result[user]) > 0 {
				break
			}
		}
	}
	return result
}
