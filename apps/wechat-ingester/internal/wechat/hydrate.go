package wechat

import (
	"io/fs"
	"path/filepath"
	"sort"
	"strings"
)

// Hydration is the on-disk signal for whether a conversation's images have been
// downloaded at full size. WeChat stores a downloaded original as a full-size
// `<name>.dat` and its thumbnail as the sibling `<name>_t.dat`. An image that
// exists only as a `_t.dat` has never been opened/downloaded — it is CDN-only
// and will be lost when WeChat's cleanup runs. Those are the files a "hydrate"
// pass (opening the chat so WeChat fetches originals) needs to materialize.

// ConvHydration reports one conversation's image hydration state.
type ConvHydration struct {
	Suffix      string // conversation hash (Msg_<suffix> / attach folder)
	FullImages  int    // images present at full size (have a non-_t .dat)
	ThumbOnly   int    // images present only as a _t thumbnail (need hydrating)
	OtherMedia  int    // non-image .dat (video/file), always plaintext on disk
}

// NeedsHydrate reports whether the conversation has thumbnail-only images.
func (c ConvHydration) NeedsHydrate() bool { return c.ThumbOnly > 0 }

// HydrationReport scans msgDir/attach and returns per-conversation hydration
// state, most-in-need first. It reads no database and needs no key, so it is a
// cheap pre-ingest planning pass: run it, hydrate the conversations it flags,
// then ingest.
func HydrationReport(msgDir string) []ConvHydration {
	base := filepath.Join(msgDir, "attach")
	// suffix -> set of full-image base names, set of thumb base names, other count
	type acc struct {
		full, thumb map[string]struct{}
		other       int
	}
	byConv := map[string]*acc{}
	get := func(suffix string) *acc {
		a := byConv[suffix]
		if a == nil {
			a = &acc{full: map[string]struct{}{}, thumb: map[string]struct{}{}}
			byConv[suffix] = a
		}
		return a
	}
	_ = filepath.WalkDir(base, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(p, ".dat") {
			return nil
		}
		rel, err := filepath.Rel(base, p)
		if err != nil {
			return nil
		}
		suffix := rel
		if i := strings.IndexAny(rel, `/\`); i >= 0 {
			suffix = rel[:i]
		}
		a := get(suffix)
		name := d.Name()
		isImage := strings.Contains(strings.ToLower(p), string(filepath.Separator)+"img"+string(filepath.Separator))
		switch {
		case !isImage:
			a.other++
		case strings.HasSuffix(name, "_t.dat"):
			a.thumb[strings.TrimSuffix(name, "_t.dat")] = struct{}{}
		default:
			a.full[strings.TrimSuffix(name, ".dat")] = struct{}{}
		}
		return nil
	})
	var out []ConvHydration
	for suffix, a := range byConv {
		thumbOnly := 0
		for b := range a.thumb {
			if _, ok := a.full[b]; !ok {
				thumbOnly++
			}
		}
		out = append(out, ConvHydration{
			Suffix:     suffix,
			FullImages: len(a.full),
			ThumbOnly:  thumbOnly,
			OtherMedia: a.other,
		})
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].ThumbOnly != out[j].ThumbOnly {
			return out[i].ThumbOnly > out[j].ThumbOnly
		}
		return out[i].Suffix < out[j].Suffix
	})
	return out
}
