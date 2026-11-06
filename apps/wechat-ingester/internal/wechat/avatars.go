package wechat

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"strings"

	"wechat-ingester/internal/db"
)

const maxStoredAvatarBytes = 200_000

// Keep smaller originals intact. Larger avatars are encoded and, if necessary,
// downsampled until they fit; they are never discarded merely for being large.
func compactAvatar(data []byte) []byte {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return nil
	}
	if len(data) <= maxStoredAvatarBytes {
		return data
	}
	picture, format, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil
	}
	for {
		var compressed bytes.Buffer
		if format == "png" {
			err = png.Encode(&compressed, picture)
		} else {
			err = jpeg.Encode(&compressed, picture, &jpeg.Options{Quality: 85})
		}
		if err != nil {
			return nil
		}
		if compressed.Len() <= maxStoredAvatarBytes {
			return compressed.Bytes()
		}
		picture = halfAvatar(picture)
	}
}

// A 2×2 box filter preserves detail and PNG alpha without another image library.
func halfAvatar(src image.Image) image.Image {
	b := src.Bounds()
	dst := image.NewNRGBA(image.Rect(0, 0, (b.Dx()+1)/2, (b.Dy()+1)/2))
	for y := 0; y < dst.Bounds().Dy(); y++ {
		for x := 0; x < dst.Bounds().Dx(); x++ {
			var r, g, blue, a, count uint32
			for sy := b.Min.Y + 2*y; sy < min(b.Min.Y+2*y+2, b.Max.Y); sy++ {
				for sx := b.Min.X + 2*x; sx < min(b.Min.X+2*x+2, b.Max.X); sx++ {
					pr, pg, pb, pa := src.At(sx, sy).RGBA()
					r += pr
					g += pg
					blue += pb
					a += pa
					count++
				}
			}
			dst.Set(x, y, color.RGBA64{R: uint16(r / count), G: uint16(g / count), B: uint16(blue / count), A: uint16(a / count)})
		}
	}
	return dst
}

// Avatars are optional: a missing cache/key must not prevent chat text backup.
// Never fetch contact URLs from Tencent or publish plaintext avatar objects.
func loadAvatars(dbDir, contactDB, work string, keys map[string][]byte, users []string) map[string][]byte {
	result := make(map[string][]byte)
	keep := func(user string, data []byte) {
		if len(result[user]) > 0 || len(data) == 0 {
			return
		}
		if compact := compactAvatar(data); len(compact) > 0 {
			result[user] = compact
		}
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
				rows, err := db.Query(dst, "SELECT username, hex(image_buffer) AS image FROM head_image WHERE username IN ("+strings.Join(quoted, ",")+") AND length(image_buffer) > 0 ORDER BY update_time DESC")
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
			if err != nil || !info.Mode().IsRegular() {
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
