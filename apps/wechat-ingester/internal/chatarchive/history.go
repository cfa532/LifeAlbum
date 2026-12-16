package chatarchive

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"wechat-ingester/internal/archive"
)

// BuildHistory creates private, encrypted monthly checkpoints. Publishing a
// checkpoint never advertises a month before its attachments have been saved.
// The final snapshot still includes unlinked originals and the complete gallery.
func BuildHistory(dir string, manifest *Manifest, key []byte) error {
	sealed, err := os.ReadFile(filepath.Join(dir, "index.json.enc"))
	if err != nil {
		return err
	}
	plain, err := Open(key, "index.json", sealed)
	if err != nil {
		return err
	}
	var index map[string]json.RawMessage
	if err = json.Unmarshal(plain, &index); err != nil {
		return err
	}
	var entries []indexEntry
	if err = json.Unmarshal(index["conversations"], &entries); err != nil {
		return err
	}
	files := map[string]File{}
	months := map[string][]File{}
	for _, f := range manifest.Files {
		files[f.Path] = f
		if strings.HasPrefix(f.Path, "chats/") {
			parts := strings.Split(f.Path, "/")
			month := strings.TrimSuffix(parts[2], ".json.enc")
			months[month] = append(months[month], f)
		}
	}
	order := make([]string, 0, len(months))
	for month := range months {
		order = append(order, month)
	}
	sort.Sort(sort.Reverse(sort.StringSlice(order)))
	counts := map[string]int{}
	available := map[string][]string{}
	cumulative := map[string]File{}
	for _, name := range []string{"key.json", "avatars.json.enc"} {
		if f, ok := files[name]; ok {
			cumulative[name] = f
		}
	}
	// Checkpoints are regenerated from this snapshot. A reused -out directory
	// must not keep (or collide with) links from an earlier capture.
	if err = os.RemoveAll(filepath.Join(dir, ".history")); err != nil {
		return err
	}
	for _, month := range order {
		phase := filepath.Join(dir, ".history", month)
		if err = os.MkdirAll(phase, 0700); err != nil {
			return err
		}
		required := map[string]File{}
		var add func(*archive.Attachment) error
		add = func(a *archive.Attachment) error {
			if a == nil {
				return nil
			}
			for _, part := range a.Parts {
				if part == nil {
					return fmt.Errorf("invalid history attachment")
				}
				name := part.File + ".enc"
				f, ok := files[name]
				if !ok {
					return fmt.Errorf("history attachment pack is missing")
				}
				required[name] = f
			}
			if err := add(a.Preview); err != nil {
				return err
			}
			return add(a.Thumbnail)
		}
		for _, f := range months[month] {
			data, e := os.ReadFile(filepath.Join(dir, filepath.FromSlash(f.Path)))
			if e != nil {
				return e
			}
			data, e = Open(key, strings.TrimSuffix(f.Path, ".enc"), data)
			if e != nil {
				return e
			}
			var content struct {
				Messages []monthMessage `json:"messages"`
			}
			if e = json.Unmarshal(data, &content); e != nil {
				return e
			}
			id := strings.Split(f.Path, "/")[1]
			counts[id] += len(content.Messages)
			available[id] = append(available[id], month)
			for _, msg := range content.Messages {
				if e = add(msg.Attachment); e != nil {
					return e
				}
			}
			required[f.Path] = f
		}
		for name, f := range required {
			cumulative[name] = f
		}
		var visible []indexEntry
		total := 0
		for _, entry := range entries {
			if len(available[entry.ID]) == 0 {
				continue
			}
			entry.Months = available[entry.ID]
			entry.Messages = counts[entry.ID]
			total += entry.Messages
			visible = append(visible, entry)
		}
		next := map[string]json.RawMessage{}
		for name, value := range index {
			next[name] = value
		}
		next["conversations"], err = json.Marshal(visible)
		if err != nil {
			return err
		}
		plain, err = json.Marshal(next)
		if err != nil {
			return err
		}
		sealed, err = Seal(key, "index.json", plain)
		if err != nil {
			return err
		}
		if err = os.WriteFile(filepath.Join(phase, "index.json.enc"), sealed, 0600); err != nil {
			return err
		}
		checkpoint := *manifest
		checkpoint.Files = nil
		checkpoint.Messages = total
		checkpoint.Conversations = len(visible)
		checkpoint.Attachments = 0
		checkpoint.AttachmentBytes = 0
		checkpoint.Delta = true
		names := make([]string, 0, len(cumulative))
		for name := range cumulative {
			names = append(names, name)
		}
		sort.Strings(names)
		for _, name := range names {
			f := cumulative[name]
			checkpoint.Files = append(checkpoint.Files, f)
			if f.Released {
				continue // listed for the node to check; there is no local copy to link
			}
			target := filepath.Join(phase, filepath.FromSlash(name))
			if err = os.MkdirAll(filepath.Dir(target), 0700); err != nil {
				return err
			}
			if err = os.Link(filepath.Join(dir, filepath.FromSlash(name)), target); err != nil {
				return err
			}
		}
		checkpoint.Files = append(checkpoint.Files, File{Path: "index.json.enc", Tag: tag(key, "index.json", plain)})
		data, e := json.Marshal(checkpoint)
		if e != nil {
			return e
		}
		if err = os.WriteFile(filepath.Join(phase, "manifest.json"), data, 0600); err != nil {
			return err
		}
	}
	data, err := json.Marshal(struct {
		Version int      `json:"version"`
		Months  []string `json:"months"`
	}{1, order})
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "history-plan.json"), data, 0600)
}

// HistoryPhases returns only locally generated fixed-format checkpoint paths.
func HistoryPhases(dir string) ([]string, error) {
	data, err := os.ReadFile(filepath.Join(dir, "history-plan.json"))
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var plan struct {
		Version int      `json:"version"`
		Months  []string `json:"months"`
	}
	if err = json.Unmarshal(data, &plan); err != nil {
		return nil, err
	}
	if plan.Version != 1 {
		return nil, fmt.Errorf("unsupported history plan")
	}
	paths := make([]string, 0, len(plan.Months))
	previous := "9999-99"
	for _, month := range plan.Months {
		if len(month) != 7 || month[4] != '-' || month >= previous {
			return nil, fmt.Errorf("invalid history order")
		}
		for i, c := range month {
			if i != 4 && (c < '0' || c > '9') {
				return nil, fmt.Errorf("invalid history month")
			}
		}
		paths = append(paths, filepath.Join(dir, ".history", month))
		previous = month
	}
	return paths, nil
}
