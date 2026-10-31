package media

import (
	"os"
	"path/filepath"
	"strings"

	"wechat-ingester/internal/model"
	"wechat-ingester/internal/talker"
)

// Resolver maps a message's media reference to an actual file inside an
// account's msg/ directory.
//
// WeChat lays media out as:
//
//	msg/attach/<md5(talker)>/<YYYY-MM>/<Img|Video|File|...>/<name-or-hash>[.ext]
//	msg/video/<...>
//	msg/file/<YYYY-MM>/<original-name>
//
// With a decrypted message row we know the conversation (talker), the month,
// the kind, and usually the file's own md5/name — enough to pin the exact file.
// Without the row we can still group by conversation folder.
type Resolver struct {
	msgDir string
}

// NewResolver builds a Resolver rooted at an account's msg/ directory.
func NewResolver(msgDir string) *Resolver {
	return &Resolver{msgDir: msgDir}
}

// Abs turns a resolved RelPath (relative to msg/) back into an absolute path.
func (r *Resolver) Abs(relPath string) string {
	return filepath.Join(r.msgDir, relPath)
}

// subdirForKind returns the attach subfolder WeChat uses for a media kind.
func subdirForKind(k model.MediaKind) string {
	switch k {
	case model.KindImage:
		return "Img"
	case model.KindVideo:
		return "Video"
	case model.KindFile:
		return "File"
	default:
		return ""
	}
}

// Resolve fills ref.RelPath (relative to msgDir) or marks ref.Missing. month is
// "YYYY-MM" derived from the message timestamp. It is tolerant: it tries the
// exact md5/name first, then falls back to any file in the expected folder when
// only one plausible candidate exists.
func (r *Resolver) Resolve(ref *model.MediaRef, talkerUser, month string) {
	if ref == nil {
		return
	}
	hash := talker.Hash(talkerUser)
	sub := subdirForKind(ref.Kind)

	// Primary location for images/videos/files attached to a conversation.
	base := filepath.Join(r.msgDir, "attach", hash, month, sub)

	// 1) exact by recorded name
	if ref.Name != "" {
		if p := firstExisting(base, ref.Name, ref.Name+".dat"); p != "" {
			ref.RelPath = rel(r.msgDir, p)
			return
		}
	}
	// 2) exact by recorded md5
	if ref.MD5 != "" {
		if p := firstExisting(base, ref.MD5, ref.MD5+".dat"); p != "" {
			ref.RelPath = rel(r.msgDir, p)
			return
		}
	}
	// 3) sole candidate in the expected folder
	if only := soleFile(base); only != "" {
		ref.RelPath = rel(r.msgDir, only)
		return
	}
	ref.Missing = true
}

func firstExisting(dir string, names ...string) string {
	for _, n := range names {
		p := filepath.Join(dir, n)
		if _, err := os.Stat(p); err == nil {
			return p
		}
	}
	return ""
}

func soleFile(dir string) string {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	var files []string
	for _, e := range entries {
		if !e.IsDir() && !strings.HasSuffix(e.Name(), "_t") { // _t = thumbnail
			files = append(files, filepath.Join(dir, e.Name()))
		}
	}
	if len(files) == 1 {
		return files[0]
	}
	return ""
}

func rel(base, p string) string {
	if r, err := filepath.Rel(base, p); err == nil {
		return r
	}
	return p
}
