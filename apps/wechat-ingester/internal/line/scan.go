// Package line locates and classifies the media LINE for Mac keeps, plaintext,
// in its on-disk cache, so it can be preserved before LINE's servers expire
// chat media (roughly one to two weeks after it is sent). Everything here is
// read-only with respect to LINE's own files and incremental: a State index
// lets repeated runs skip what they have already seen.
//
// This is the shared core used by both the local archive (cmd/line-media-
// archiver) and the node push (the ingester's `line-push`). It is Tier-1: the
// cache is content-addressed with no per-conversation labels and mixes chat
// photos with stickers and profile pictures, so this keeps the files but does
// not attribute them to a chat or sender.
package line

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"time"
)

// Media is one media file selected for archiving.
type Media struct {
	SrcPath string
	Hash    string
	Ext     string
	Type    string
	MTime   time.Time
	Size    int64
}

// RelPath is the archive-relative destination for a media file: grouped by
// month (from its timestamp) and sharded by hash prefix.
func (m Media) RelPath() string {
	return filepath.Join(m.MTime.Format("2006-01"), m.Hash[:2], m.Hash+m.Ext)
}

// ScanResult reports what one scan found. New holds media not yet in the
// state's Archived set; the caller copies or pushes those and records them.
type ScanResult struct {
	Scanned   int // every regular file visited
	Candidate int // files at or above minBytes we inspected
	Cached    int // candidates classified from the state index (not re-read)
	Opaque    int // large non-media (encrypted .eimg, internal blobs) skipped
	Duplicate int // media already archived, or a duplicate within this scan
	Errors    int // directory entries the walk could not read (e.g. permission)
	New       []Media
}

// DefaultCacheRoot is LINE for Mac's persistent on-disk store (empty off macOS).
// Decoded chat photos live under Real/Library/Data/Caches, but videos and other
// media sit elsewhere under Real, so we scan the whole Real subtree; the
// magic-byte filter selects the actual media. We stop at Real and skip the
// sibling tmp/ staging area (half-written transfers) and the sandbox container
// (only the encrypted .edb).
func DefaultCacheRoot() string {
	home, err := os.UserHomeDir()
	if err != nil || runtime.GOOS != "darwin" {
		return ""
	}
	return filepath.Join(home, "Library", "Group Containers",
		"VUTU7AKEUR.jp.naver.line.mac", "Real")
}

// Scan walks the cache under root, updates st.Sources, and returns the media
// not yet recorded in st.Archived. It does not copy or upload anything and does
// not save the state; the caller does both after acting on New. A single
// unreadable entry is skipped rather than aborting the sweep.
func Scan(root string, st *State, minBytes int64) (*ScanResult, error) {
	res := &ScanResult{}
	seen := map[string]bool{} // content hashes seen in this scan (intra-run dedup)
	err := filepath.WalkDir(root, func(p string, d os.DirEntry, err error) error {
		if err != nil {
			// A single unreadable entry (permission, a race with LINE writing)
			// is skipped, but counted so the caller can tell "nothing to do"
			// apart from "could not read the cache".
			res.Errors++
			return nil
		}
		if d.IsDir() || !d.Type().IsRegular() {
			return nil
		}
		res.Scanned++
		info, err := d.Info()
		if err != nil || info.Size() < minBytes {
			return nil
		}
		res.Candidate++

		rec, ok := st.Sources[p]
		if ok && rec.Size == info.Size() && rec.MTime == info.ModTime().Unix() {
			res.Cached++
		} else {
			hdr, sum, herr := hashFile(p)
			if herr != nil {
				return nil // unreadable mid-walk; skip
			}
			k := classify(hdr)
			rec = SourceRec{Size: info.Size(), MTime: info.ModTime().Unix(), Hash: sum, Keep: k.keep, Type: k.name, Ext: k.ext}
			st.Sources[p] = rec
		}

		if !rec.Keep {
			res.Opaque++
			return nil
		}
		if seen[rec.Hash] {
			res.Duplicate++
			return nil
		}
		seen[rec.Hash] = true
		if _, done := st.Archived[rec.Hash]; done {
			res.Duplicate++
			return nil
		}
		res.New = append(res.New, Media{SrcPath: p, Hash: rec.Hash, Ext: rec.Ext, Type: rec.Type, MTime: info.ModTime(), Size: info.Size()})
		return nil
	})
	if err != nil {
		return nil, err
	}
	return res, nil
}

// hashFile reads a file once, returning its first 16 bytes (for type detection)
// and the sha256 of the whole content (for de-duplication).
func hashFile(path string) (header []byte, sum string, err error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, "", err
	}
	defer f.Close()
	h := sha256.New()
	buf := make([]byte, 32*1024)
	first := true
	for {
		n, rerr := f.Read(buf)
		if n > 0 {
			if first {
				header = append(header, buf[:min(n, 16)]...)
				first = false
			}
			h.Write(buf[:n])
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			return nil, "", rerr
		}
	}
	return header, hex.EncodeToString(h.Sum(nil)), nil
}

// CopyInto writes src to dst atomically (temp + rename) and preserves the
// source modification time, which is our only timestamp for the media.
func CopyInto(dst, src string, mtime time.Time) error {
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp := dst + ".tmp"
	w, err := os.OpenFile(tmp, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	if _, err := io.Copy(w, in); err != nil {
		w.Close()
		os.Remove(tmp)
		return err
	}
	if err := w.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, dst); err != nil {
		return err
	}
	return os.Chtimes(dst, mtime, mtime)
}
