// Command line-media-archiver preserves the photos, videos and files received
// in LINE chats before LINE's servers expire them (chat media is purged roughly
// one to two weeks after it is sent). The LINE desktop app on macOS decodes
// received media and keeps it, plaintext, in a long-lived on-disk cache:
//
//	~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/Real/Library/Data/Caches/<id>/…
//
// This tool copies that media out into a durable, de-duplicated, date-foldered
// archive on the computer. It is read-only with respect to LINE's own files and
// incremental: each run only handles what is new, so it is cheap to run often —
// which is what beats the expiry clock.
//
// This is the Tier-1 (unattributed media bucket) step. The cache is content-
// addressed with no per-conversation labels and mixes chat photos with
// stickers, profile pictures and UI art, so this tool keeps the files (the
// user's stated goal) but does not attribute them to a chat or sender; that is
// a later tier that joins a message database. The archive directory is an
// ordinary folder of media, ready to be swept into LifeDrive.
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"time"
)

// defaultCacheRoot is LINE for Mac's persistent on-disk store. Decoded chat
// photos live under Real/Library/Data/Caches, but videos and other media sit
// elsewhere under Real, so we scan the whole Real subtree of the group
// container (the team identifier and container name are stable across installs;
// the magic-byte filter selects the actual media). We deliberately stop at Real
// and skip the sibling tmp/ staging area, which holds only half-written
// transfers, and the sandbox container, which holds only the encrypted .edb.
func defaultCacheRoot() string {
	home, err := os.UserHomeDir()
	if err != nil || runtime.GOOS != "darwin" {
		return ""
	}
	return filepath.Join(home, "Library", "Group Containers",
		"VUTU7AKEUR.jp.naver.line.mac", "Real")
}

type counters struct {
	scanned   int   // every regular file visited
	candidate int   // files at or above -min-bytes we inspected
	archived  int   // new media copied this run
	dupHash   int   // media whose content was already archived
	unchanged int   // source files skipped via the state index
	opaque    int   // large non-media (encrypted .eimg, internal blobs) skipped
	bytes     int64 // bytes copied this run
	byType    map[string]int
}

func main() {
	cache := flag.String("cache", "", "LINE media cache root (default: auto-locate the macOS group container)")
	out := flag.String("out", "", "durable archive directory to write media into (required)")
	statePath := flag.String("state", "", "incremental state file (default: <out>/.line-archive-state.json)")
	minBytes := flag.Int64("min-bytes", 16384, "ignore files smaller than this (filters stickers/emoji/UI art)")
	dryRun := flag.Bool("dry-run", false, "scan and report, but copy nothing and do not update state")
	verbose := flag.Bool("verbose", false, "log each archived file")
	flag.Parse()

	if err := run(*cache, *out, *statePath, *minBytes, *dryRun, *verbose); err != nil {
		fmt.Fprintln(os.Stderr, "line-media-archiver:", err)
		os.Exit(1)
	}
}

func run(cache, out, statePath string, minBytes int64, dryRun, verbose bool) error {
	if out == "" {
		return fmt.Errorf("-out is required (the durable archive directory)")
	}
	if cache == "" {
		cache = defaultCacheRoot()
	}
	if cache == "" {
		return fmt.Errorf("could not locate the LINE media cache; pass -cache explicitly")
	}
	if fi, err := os.Stat(cache); err != nil || !fi.IsDir() {
		return fmt.Errorf("LINE media cache not found at %q (is LINE for Mac installed and signed in?): %w", cache, err)
	}
	if statePath == "" {
		statePath = filepath.Join(out, ".line-archive-state.json")
	}
	st, err := loadState(statePath)
	if err != nil {
		return fmt.Errorf("reading state: %w", err)
	}
	if !dryRun {
		if err := os.MkdirAll(out, 0o755); err != nil {
			return err
		}
	}

	c := counters{byType: map[string]int{}}
	walkErr := filepath.WalkDir(cache, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			// A single unreadable entry (permissions, a race with LINE
			// writing) must not abort the whole sweep.
			return nil
		}
		if d.IsDir() || !d.Type().IsRegular() {
			return nil
		}
		c.scanned++
		info, err := d.Info()
		if err != nil {
			return nil
		}
		if info.Size() < minBytes {
			return nil
		}
		c.candidate++

		// Fast path: an unchanged source we have already hashed is skipped
		// without reopening it.
		if rec, ok := st.Sources[path]; ok && rec.Size == info.Size() && rec.MTime == info.ModTime().Unix() {
			c.unchanged++
			return nil
		}

		hdr, sum, err := hashFile(path)
		if err != nil {
			return nil // unreadable mid-walk; skip
		}
		k := classify(hdr)
		if !dryRun {
			st.Sources[path] = sourceRec{Size: info.Size(), MTime: info.ModTime().Unix(), Hash: sum}
		}
		if !k.keep {
			c.opaque++
			return nil
		}
		if _, ok := st.Archived[sum]; ok {
			c.dupHash++
			return nil
		}

		rel := filepath.Join(info.ModTime().Format("2006-01"), sum[:2], sum+k.ext)
		if !dryRun {
			if err := copyInto(filepath.Join(out, rel), path, info.ModTime()); err != nil {
				return fmt.Errorf("copying %s: %w", rel, err)
			}
			st.Archived[sum] = archiveRec{Path: rel, Bytes: info.Size(), Type: k.name, First: time.Now().UTC().Format(time.RFC3339)}
		}
		c.archived++
		c.bytes += info.Size()
		c.byType[k.name]++
		if verbose {
			fmt.Printf("  + %s  %s  (%d bytes)\n", k.name, rel, info.Size())
		}
		return nil
	})
	if walkErr != nil {
		return walkErr
	}

	if !dryRun {
		if err := st.save(statePath); err != nil {
			return fmt.Errorf("saving state: %w", err)
		}
	}
	report(cache, out, statePath, c, dryRun, len(st.Archived))
	return nil
}

// hashFile reads a file once, returning its first bytes (for type detection)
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

// copyInto writes src to dst atomically (temp + rename) and preserves the
// source modification time, which is our only timestamp for the media.
func copyInto(dst, src string, mtime time.Time) error {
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

func report(cache, out, statePath string, c counters, dryRun bool, totalArchived int) {
	mode := ""
	if dryRun {
		mode = " (dry run: nothing written)"
	}
	fmt.Printf("LINE media archive%s\n", mode)
	fmt.Printf("  cache:   %s\n", cache)
	fmt.Printf("  archive: %s\n", out)
	fmt.Printf("  state:   %s\n", statePath)
	fmt.Printf("  scanned %d files, %d candidates (>= threshold)\n", c.scanned, c.candidate)
	fmt.Printf("  new media archived: %d (%s)\n", c.archived, humanBytes(c.bytes))
	fmt.Printf("  skipped: %d unchanged, %d already archived, %d opaque/encrypted\n", c.unchanged, c.dupHash, c.opaque)
	if len(c.byType) > 0 {
		types := make([]string, 0, len(c.byType))
		for t := range c.byType {
			types = append(types, t)
		}
		sort.Strings(types)
		fmt.Printf("  new by type:")
		for _, t := range types {
			fmt.Printf(" %s=%d", t, c.byType[t])
		}
		fmt.Println()
	}
	if !dryRun {
		fmt.Printf("  archive now holds %d media files in total\n", totalArchived)
	}
}

func humanBytes(n int64) string {
	const u = 1024
	if n < u {
		return fmt.Sprintf("%d B", n)
	}
	div, exp := int64(u), 0
	for v := n / u; v >= u; v /= u {
		div *= u
		exp++
	}
	return fmt.Sprintf("%.1f %cB", float64(n)/float64(div), "KMGTPE"[exp])
}
