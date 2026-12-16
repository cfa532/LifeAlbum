package chatarchive

import (
	"bytes"
	"crypto/md5"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"wechat-ingester/internal/archive"
)

const mediaPackSize = 8 << 20

type mediaSource struct {
	Size     int64  `json:"size"`
	Modified int64  `json:"modified"`
	ID       string `json:"id"`
}

type mediaJournal struct {
	Version int                            `json:"version"`
	Sources map[string]mediaSource         `json:"sources"`
	Items   map[string]*archive.Attachment `json:"items"`
	Packs   map[string]File                `json:"packs"`
	// Released maps a pack the node has committed, and this computer has
	// removed, to its ciphertext size.
	Released map[string]int64 `json:"released,omitempty"`
}

// MediaArchive keeps a private source journal on the computer, and each
// encrypted pack until the node has committed it. Source cleanup never drops an
// already-captured attachment from the backup. A plan against the receiver's
// actual catalog skips packs it already holds.
type MediaArchive struct {
	DeletionCutoffs map[string]int64
	root            string
	key             []byte
	journal         mediaJournal
	buffer          bytes.Buffer
	pending         []*archive.AttachmentPart
	unlock          func() error
}

func OpenMediaArchive(root string, key []byte) (*MediaArchive, error) {
	if err := os.MkdirAll(filepath.Join(root, "media"), 0700); err != nil {
		return nil, err
	}
	unlock, err := lockMedia(filepath.Join(root, "capture.lock"))
	if err != nil {
		return nil, err
	}
	ready := false
	defer func() {
		if !ready {
			_ = unlock()
		}
	}()
	m := &MediaArchive{root: root, key: key, journal: mediaJournal{Version: 1, Sources: map[string]mediaSource{}, Items: map[string]*archive.Attachment{}, Packs: map[string]File{}}}
	m.unlock = unlock
	b, err := os.ReadFile(filepath.Join(root, "journal.json"))
	if err == nil {
		if err = json.Unmarshal(b, &m.journal); err != nil {
			return nil, fmt.Errorf("attachment journal: %w", err)
		}
		if m.journal.Version != 1 || m.journal.Sources == nil || m.journal.Items == nil || m.journal.Packs == nil {
			return nil, errors.New("unsupported attachment journal")
		}
	} else if !os.IsNotExist(err) {
		return nil, err
	}
	ready = true
	return m, nil
}

func (m *MediaArchive) Close() error {
	if m.unlock != nil {
		unlock := m.unlock
		m.unlock = nil
		return unlock()
	}
	return nil
}

func (m *MediaArchive) Existing(source string) *archive.Attachment {
	return m.journal.Items[m.journal.Sources[source].ID]
}

func (m *MediaArchive) AddFile(source, path, name, kind, format, conversation string) (*archive.Attachment, error) {
	info, err := os.Lstat(path)
	if os.IsNotExist(err) {
		return m.Existing(source), nil
	}
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("attachment source is not a regular file")
	}
	if old, ok := m.journal.Sources[source]; ok && old.Size == info.Size() && old.Modified == info.ModTime().UnixNano() {
		if item := m.journal.Items[old.ID]; item != nil {
			linkConversation(item, conversation)
			return item, nil
		}
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	item, err := m.add(source, f, name, kind, format, conversation, info.ModTime())
	if err != nil {
		return nil, err
	}
	after, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if after.Size() != info.Size() || after.ModTime() != info.ModTime() || item.Size != info.Size() {
		return nil, errors.New("attachment changed during capture; retry after its download finishes")
	}
	m.journal.Sources[source] = mediaSource{Size: info.Size(), Modified: info.ModTime().UnixNano(), ID: item.ID}
	return item, nil
}

func (m *MediaArchive) AddBytes(source string, data []byte, name, kind, format, conversation string, when time.Time) (*archive.Attachment, error) {
	digest := sha256.Sum256(data)
	checksum := hex.EncodeToString(digest[:])
	if old := m.Existing(source); old != nil && old.SHA256 == checksum {
		linkConversation(old, conversation)
		return old, nil
	}
	item, err := m.add(source, bytes.NewReader(data), name, kind, format, conversation, when)
	if err == nil {
		m.journal.Sources[source] = mediaSource{Size: int64(len(data)), ID: item.ID}
	}
	return item, err
}

func linkConversation(item *archive.Attachment, id string) {
	if id == "" {
		return
	}
	if item.ConversationID == "" {
		item.ConversationID = id
		return
	}
	if item.ConversationID == id {
		return
	}
	for _, known := range item.ConversationIDs {
		if known == id {
			return
		}
	}
	item.ConversationIDs = append(item.ConversationIDs, id)
}

func (m *MediaArchive) add(source string, reader io.Reader, name, kind, format, conversation string, when time.Time) (*archive.Attachment, error) {
	item := &archive.Attachment{Name: filepath.Base(name), Kind: kind, Format: format, ConversationID: conversation, Time: when.Format(time.RFC3339), Parts: []*archive.AttachmentPart{}, RelativePath: strings.TrimPrefix(source, "file/")}
	h := sha256.New()
	legacyHash := md5.New()
	for {
		if m.buffer.Len() == mediaPackSize {
			if err := m.flush(); err != nil {
				return nil, err
			}
		}
		space := mediaPackSize - m.buffer.Len()
		start := m.buffer.Len()
		n, err := io.CopyN(io.MultiWriter(&m.buffer, h, legacyHash), reader, int64(space))
		if n > 0 {
			part := &archive.AttachmentPart{Offset: int64(start), Size: int(n)}
			m.pending = append(m.pending, part)
			item.Parts = append(item.Parts, part)
			item.Size += n
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
	}
	item.SHA256 = hex.EncodeToString(h.Sum(nil))
	item.MD5 = hex.EncodeToString(legacyHash.Sum(nil))
	id := sha256.Sum256([]byte(source + "\x00" + item.SHA256))
	item.ID = hex.EncodeToString(id[:])
	m.journal.Items[item.ID] = item
	return item, nil
}

func (m *MediaArchive) flush() error {
	if m.buffer.Len() == 0 {
		return nil
	}
	plain := m.buffer.Bytes()
	id := tag(m.key, "media-pack", plain)
	name := "media/" + id + ".bin"
	data, err := Seal(m.key, name, plain)
	if err != nil {
		return err
	}
	rel := name + ".enc"
	if err = privateAtomicWrite(filepath.Join(m.root, filepath.FromSlash(rel)), data); err != nil {
		return err
	}
	m.journal.Packs[rel] = File{Path: rel, Tag: tag(m.key, name, plain)}
	delete(m.journal.Released, rel) // the same content captured again is local again
	for _, part := range m.pending {
		part.File = name
	}
	m.pending = nil
	m.buffer.Reset()
	return nil
}

func privateAtomicWrite(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".capture-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (m *MediaArchive) Finish() error {
	if err := m.flush(); err != nil {
		return err
	}
	return m.saveJournal()
}

func (m *MediaArchive) saveJournal() error {
	b, err := json.Marshal(m.journal)
	if err != nil {
		return err
	}
	return privateAtomicWrite(filepath.Join(m.root, "journal.json"), b)
}

// ReleaseStored removes this computer's copies of the manifest's packs and
// returns the bytes freed. Call it only after the node has accepted the complete
// manifest: the receiver answers once every file in it is committed. The journal
// is saved first, so an interrupted removal finishes on the next backup instead
// of leaving a pack that is neither here nor known to be on the node.
func (m *MediaArchive) ReleaseStored(manifest *Manifest) (int64, error) {
	if m.journal.Released == nil {
		m.journal.Released = map[string]int64{}
	}
	var freed int64
	for _, file := range manifest.Files {
		pack, ok := m.journal.Packs[file.Path]
		if _, released := m.journal.Released[file.Path]; !ok || pack.Tag != file.Tag || released {
			continue
		}
		info, err := os.Stat(filepath.Join(m.root, filepath.FromSlash(file.Path)))
		if err != nil {
			return 0, err
		}
		m.journal.Released[file.Path] = info.Size()
		freed += info.Size()
	}
	if freed > 0 {
		if err := m.saveJournal(); err != nil {
			return 0, err
		}
	}
	return freed, m.removeReleased()
}

func (m *MediaArchive) removeReleased() error {
	for name := range m.journal.Released {
		if err := os.Remove(filepath.Join(m.root, filepath.FromSlash(name))); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return nil
}

func (m *MediaArchive) Catalog() []*archive.Attachment {
	items := make([]*archive.Attachment, 0, len(m.journal.Items))
	for _, item := range m.journal.Items {
		items = append(items, item)
	}
	sort.Slice(items, func(i, j int) bool { return items[i].ID < items[j].ID })
	return items
}

// AddToManifest hard-links ciphertext into a staging bundle; originals, image
// keys, and the plaintext source journal never leave this computer.
func (m *MediaArchive) AddToManifest(out string, manifest *Manifest, only ...map[string]bool) error {
	if err := os.MkdirAll(filepath.Join(out, "media"), 0700); err != nil {
		return err
	}
	names := make([]string, 0, len(m.journal.Packs))
	for name := range m.journal.Packs {
		if len(only) > 0 && !only[0][name] {
			continue
		}
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		if !strings.HasPrefix(name, "media/") || filepath.Base(name) != strings.TrimPrefix(name, "media/") {
			return errors.New("invalid media journal pack path")
		}
		if _, released := m.journal.Released[name]; released {
			file := m.journal.Packs[name]
			file.Released = true
			manifest.Files = append(manifest.Files, file)
			continue
		}
		src, dst := filepath.Join(m.root, filepath.FromSlash(name)), filepath.Join(out, filepath.FromSlash(name))
		// A reused -out directory already holds this pack. Reuse the link
		// instead of letting a failed Link fall through to a full copy.
		if a, e := os.Stat(src); e == nil {
			if b, e := os.Stat(dst); e == nil && os.SameFile(a, b) {
				manifest.Files = append(manifest.Files, m.journal.Packs[name])
				continue
			}
		}
		if err := os.Remove(dst); err != nil && !os.IsNotExist(err) {
			return err
		}
		if err := os.Link(src, dst); err != nil {
			b, e := os.ReadFile(src)
			if e != nil {
				return e
			}
			if e = privateAtomicWrite(dst, b); e != nil {
				return e
			}
		}
		manifest.Files = append(manifest.Files, m.journal.Packs[name])
	}
	return nil
}

func (m *MediaArchive) Stage(out string, manifest *Manifest) error {
	if err := m.Finish(); err != nil {
		return err
	}
	items := m.Catalog()
	if len(manifest.DeletionCutoffs) > 0 {
		kept := items[:0]
		for _, item := range items {
			if attachmentAllowed(item, manifest.DeletionCutoffs) {
				kept = append(kept, item)
			}
		}
		items = kept
	}
	plain, err := json.Marshal(map[string]any{"version": 1, "attachments": items})
	if err != nil {
		return err
	}
	data, err := Seal(m.key, "attachments.json", plain)
	if err != nil {
		return err
	}
	if err = privateAtomicWrite(filepath.Join(out, "attachments.json.enc"), data); err != nil {
		return err
	}
	manifest.Files = append(manifest.Files, File{Path: "attachments.json.enc", Tag: tag(m.key, "attachments.json", plain)})
	for _, item := range items {
		if item.Kind != "preview" {
			manifest.Attachments++
			manifest.AttachmentBytes += item.Size
		}
	}
	used := map[string]bool{}
	var add func(*archive.Attachment)
	add = func(item *archive.Attachment) {
		if item == nil {
			return
		}
		for _, part := range item.Parts {
			used[part.File+".enc"] = true // journal pack names are ciphertext paths
		}
		add(item.Preview)
		add(item.Thumbnail)
	}
	for _, item := range items {
		add(item)
	}
	return m.AddToManifest(out, manifest, used)
}

func (m *MediaArchive) AllowsChatMessage(id string, when time.Time) bool {
	return m.DeletionCutoffs[id] == 0 || when.Unix() > m.DeletionCutoffs[id]
}
