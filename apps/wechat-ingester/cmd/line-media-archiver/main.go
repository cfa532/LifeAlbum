// Command line-media-archiver copies the photos, videos and voice messages LINE
// for Mac keeps in its on-disk cache into a durable, de-duplicated, date-
// foldered archive on the computer, before LINE's servers expire chat media.
// It is read-only on LINE's files and incremental. This is the local-export
// front end; the shared logic lives in internal/line, and the ingester's
// `line-push` subcommand uses the same core to send the media to a node.
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"time"

	"wechat-ingester/internal/line"
)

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
		cache = line.DefaultCacheRoot()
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
	st, err := line.LoadState(statePath)
	if err != nil {
		return fmt.Errorf("reading state: %w", err)
	}
	if !dryRun {
		if err := os.MkdirAll(out, 0o755); err != nil {
			return err
		}
	}

	res, err := line.Scan(cache, st, minBytes)
	if err != nil {
		return err
	}

	var bytes int64
	byType := map[string]int{}
	for _, m := range res.New {
		rel := m.RelPath()
		if !dryRun {
			if err := line.CopyInto(filepath.Join(out, rel), m.SrcPath, m.MTime); err != nil {
				return fmt.Errorf("copying %s: %w", rel, err)
			}
			st.Archived[m.Hash] = line.ArchiveRec{Path: rel, Bytes: m.Size, Type: m.Type, First: time.Now().UTC().Format(time.RFC3339)}
		}
		bytes += m.Size
		byType[m.Type]++
		if verbose {
			fmt.Printf("  + %s  %s  (%d bytes)\n", m.Type, rel, m.Size)
		}
	}
	if !dryRun {
		if err := st.Save(statePath); err != nil {
			return fmt.Errorf("saving state: %w", err)
		}
	}

	mode := ""
	if dryRun {
		mode = " (dry run: nothing written)"
	}
	fmt.Printf("LINE media archive%s\n", mode)
	fmt.Printf("  cache:   %s\n", cache)
	fmt.Printf("  archive: %s\n", out)
	fmt.Printf("  state:   %s\n", statePath)
	fmt.Printf("  scanned %d files, %d candidates (>= threshold)\n", res.Scanned, res.Candidate)
	fmt.Printf("  new media archived: %d (%s)\n", len(res.New), humanBytes(bytes))
	fmt.Printf("  skipped: %d cached, %d already archived or duplicate, %d opaque/encrypted\n", res.Cached, res.Duplicate, res.Opaque)
	if len(byType) > 0 {
		types := make([]string, 0, len(byType))
		for t := range byType {
			types = append(types, t)
		}
		sort.Strings(types)
		fmt.Printf("  new by type:")
		for _, t := range types {
			fmt.Printf(" %s=%d", t, byType[t])
		}
		fmt.Println()
	}
	if !dryRun {
		fmt.Printf("  archive now holds %d media files in total\n", len(st.Archived))
	}
	return nil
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
