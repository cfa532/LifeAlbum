package chatarchive

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"wechat-ingester/internal/archive"
)

type Verification struct {
	Attachments int   `json:"attachments"`
	Bytes       int64 `json:"bytes"`
	Packs       int   `json:"packs"`
}

// Verify reads every encrypted pack from the node and verifies its plaintext
// tag. Verified ciphertext replaces only its own local cache entry. It then
// reconstructs every attachment locally, checks its full SHA-256, and never
// writes a plaintext restore or sends the archive key/password to the node.
// Packs this computer has released are restored for the check and removed again.
func (m *MediaArchive) Verify(snapshot string, manifest *Manifest, fetch func(string, int64) ([]byte, error)) (result Verification, err error) {
	defer func() {
		if e := m.removeReleased(); err == nil {
			err = e
		}
	}()
	if err := ValidateManifest(manifest); err != nil {
		return result, err
	}
	files := map[string]File{}
	for _, file := range manifest.Files {
		files[file.Path] = file
	}
	var catalog struct {
		Version     int                   `json:"version"`
		Attachments []*archive.Attachment `json:"attachments"`
	}
	expectedCount, expectedBytes := manifest.Attachments, manifest.AttachmentBytes
	if _, full := files["attachments.json.enc"]; full {
		info, err := os.Stat(filepath.Join(snapshot, "attachments.json.enc"))
		if err != nil {
			return result, err
		}
		ciphertext, err := fetch("attachments.json.enc", info.Size())
		if err != nil {
			return result, err
		}
		plain, err := Open(m.key, "attachments.json", ciphertext)
		if err != nil {
			return result, err
		}
		if tag(m.key, "attachments.json", plain) != files["attachments.json.enc"].Tag {
			return result, errors.New("node attachment catalog differs from this snapshot")
		}
		if json.Unmarshal(plain, &catalog) != nil || catalog.Version != 1 {
			return result, errors.New("invalid attachment catalog")
		}
		// Validate the chat links, index, key file, and avatars too. A correct
		// media catalog alone cannot prove that a reader can find its files.
		var metadata []string
		for name := range files {
			if name != "attachments.json.enc" && !strings.HasPrefix(name, "media/") {
				metadata = append(metadata, name)
			}
		}
		sort.Strings(metadata)
		for i, name := range metadata {
			info, e := os.Stat(filepath.Join(snapshot, filepath.FromSlash(name)))
			if e != nil {
				return result, e
			}
			data, e := fetch(name, info.Size())
			if e != nil {
				return result, e
			}
			associated := strings.TrimSuffix(name, ".enc")
			if strings.HasSuffix(name, ".enc") {
				data, e = Open(m.key, associated, data)
				if e != nil {
					return result, e
				}
			}
			if tag(m.key, associated, data) != files[name].Tag {
				return result, fmt.Errorf("remote metadata differs from capture: %s", name)
			}
			if (i+1)%128 == 0 {
				fmt.Printf("read-back verified %d of %d chat metadata files\n", i+1, len(metadata))
			}
		}
	} else {
		// A monthly checkpoint can be verified before the complete gallery is published.
		seen := map[string]bool{}
		var add func(*archive.Attachment)
		add = func(a *archive.Attachment) {
			if a == nil || seen[a.ID] {
				return
			}
			seen[a.ID] = true
			catalog.Attachments = append(catalog.Attachments, a)
			if a.Kind != "preview" {
				expectedCount++
				expectedBytes += a.Size
			}
			add(a.Preview)
			add(a.Thumbnail)
		}
		for name, file := range files {
			if !strings.HasPrefix(name, "chats/") {
				continue
			}
			info, err := os.Stat(filepath.Join(snapshot, filepath.FromSlash(name)))
			if err != nil {
				return result, err
			}
			data, err := fetch(name, info.Size())
			if err != nil {
				return result, err
			}
			associated := strings.TrimSuffix(name, ".enc")
			plain, err := Open(m.key, associated, data)
			if err != nil {
				return result, err
			}
			if tag(m.key, associated, plain) != file.Tag {
				return result, errors.New("remote chat month differs from checkpoint")
			}
			var month struct {
				Messages []monthMessage `json:"messages"`
			}
			if err = json.Unmarshal(plain, &month); err != nil {
				return result, err
			}
			for _, msg := range month.Messages {
				add(msg.Attachment)
			}
		}
	}
	var packs []string
	for name := range files {
		if strings.HasPrefix(name, "media/") {
			packs = append(packs, name)
		}
	}
	sort.Strings(packs)
	for i, name := range packs {
		local := filepath.Join(m.root, filepath.FromSlash(name))
		size, released := m.journal.Released[name]
		if !released {
			info, e := os.Stat(local)
			if e != nil {
				return result, e
			}
			size = info.Size()
		}
		data, e := fetch(name, size)
		if e != nil {
			return result, e
		}
		associated := strings.TrimSuffix(name, ".enc")
		body, e := Open(m.key, associated, data)
		if e != nil {
			return result, e
		}
		if tag(m.key, associated, body) != files[name].Tag {
			return result, errors.New("read-back attachment pack checksum mismatch")
		}
		// Snapshots hard-link these immutable packs. Replacing identical bytes
		// would retain another full archive's disk allocation unnecessarily.
		var held []byte
		if !released {
			if held, e = os.ReadFile(local); e != nil {
				return result, e
			}
		}
		if !bytes.Equal(held, data) {
			if e = privateAtomicWrite(local, data); e != nil {
				return result, e
			}
		}
		result.Packs++
		if (i+1)%32 == 0 {
			fmt.Printf("read-back verified %d of %d attachment packs\n", i+1, len(packs))
		}
	}
	cache := map[string][]byte{}
	var order []string
	for _, item := range catalog.Attachments {
		if item == nil || item.Size < 0 || !tagRE.MatchString(item.SHA256) {
			return result, errors.New("invalid attachment checksum metadata")
		}
		for _, part := range item.Parts {
			if part == nil {
				return result, errors.New("invalid attachment part")
			}
			if _, verified := files[part.File+".enc"]; !verified || !strings.HasPrefix(part.File, "media/") {
				return result, errors.New("attachment references an unverified pack")
			}
		}
	}
	// Neighboring originals share packs; group them to avoid rereading many
	// gigabytes of the same pack for randomly ordered small attachments.
	sort.SliceStable(catalog.Attachments, func(i, j int) bool {
		a, b := catalog.Attachments[i], catalog.Attachments[j]
		if len(a.Parts) == 0 || len(b.Parts) == 0 {
			return len(a.Parts) < len(b.Parts)
		}
		if a.Parts[0].File != b.Parts[0].File {
			return a.Parts[0].File < b.Parts[0].File
		}
		return a.Parts[0].Offset < b.Parts[0].Offset
	})
	for i, item := range catalog.Attachments {
		h := sha256.New()
		var size int64
		for _, part := range item.Parts {
			if part == nil || part.Offset < 0 || part.Size <= 0 || !fileRE.MatchString(part.File+".enc") || !strings.HasPrefix(part.File, "media/") {
				return result, errors.New("invalid attachment part")
			}
			body := cache[part.File]
			if body == nil {
				data, e := os.ReadFile(filepath.Join(m.root, filepath.FromSlash(part.File+".enc")))
				if e != nil {
					return result, e
				}
				body, e = Open(m.key, part.File, data)
				if e != nil {
					return result, e
				}
				if len(order) >= 8 {
					delete(cache, order[0])
					order = order[1:]
				}
				cache[part.File] = body
				order = append(order, part.File)
			}
			if part.Offset > int64(len(body)) || int64(part.Size) > int64(len(body))-part.Offset {
				return result, errors.New("attachment part lies outside its pack")
			}
			_, _ = h.Write(body[part.Offset : part.Offset+int64(part.Size)])
			size += int64(part.Size)
		}
		if size != item.Size || hex.EncodeToString(h.Sum(nil)) != item.SHA256 {
			return result, errors.New("restored attachment SHA-256 mismatch")
		}
		if item.Kind != "preview" {
			result.Attachments++
			result.Bytes += size
		}
		if (i+1)%5000 == 0 {
			fmt.Printf("reconstructed and SHA-256 verified %d attachment catalog items\n", i+1)
		}
	}
	if result.Attachments != expectedCount || result.Bytes != expectedBytes {
		return result, errors.New("restored attachment count or byte total differs from capture")
	}
	return result, nil
}
