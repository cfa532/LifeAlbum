// Package archive writes the durable, portable output: a content-addressed
// media store plus per-conversation JSON manifests. This is what LifeDrive
// ingests, and what preserves media before WeChat's own cleanup removes it.
package archive

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"wechat-ingester/internal/model"
)

// Archive is a writable archive rooted at a directory.
type Archive struct {
	root string
}

// Open prepares an archive directory layout under root.
func Open(root string) (*Archive, error) {
	for _, d := range []string{root, filepath.Join(root, "media"), filepath.Join(root, "conversations")} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			return nil, fmt.Errorf("archive: mkdir %q: %w", d, err)
		}
	}
	return &Archive{root: root}, nil
}

// StoreMedia copies bytes into the content-addressed media store and returns
// the archive-relative path ("media/ab/<sha256>.<ext>"). Identical content is
// stored once (natural dedupe of WeChat's "(1)" duplicates).
func (a *Archive) StoreMedia(data []byte, ext string) (string, error) {
	sum := sha256.Sum256(data)
	h := hex.EncodeToString(sum[:])
	name := h
	if ext != "" {
		name = h + "." + ext
	}
	rel := filepath.Join("media", h[:2], name)
	abs := filepath.Join(a.root, rel)
	if _, err := os.Stat(abs); err == nil {
		return rel, nil // already stored
	}
	if err := os.MkdirAll(filepath.Dir(abs), 0o700); err != nil {
		return "", err
	}
	if err := atomicWrite(abs, data); err != nil {
		return "", err
	}
	return rel, nil
}

// Abs resolves an archive-relative path (e.g. a MediaEntry.ArchiveAt) to an
// absolute path on disk, for handing to a backend that uploads the file.
func (a *Archive) Abs(rel string) string {
	return filepath.Join(a.root, rel)
}

// StoreFile copies a file from disk into the media store by streaming through a
// hash, so large videos are not held in memory.
func (a *Archive) StoreFile(srcPath, ext string) (string, error) {
	data, err := os.ReadFile(srcPath)
	if err != nil {
		return "", err
	}
	return a.StoreMedia(data, ext)
}

// MediaEntry is a media attachment as recorded in a manifest. An attachment is
// preserved to the user's LePan node and referenced by a durable IPFS share
// link; LePanURL/CID are filled once BackupStatus is "backed_up", and the local
// copy (ArchiveAt) is retained as a fallback until then.
type MediaEntry struct {
	Kind         string `json:"kind"`
	Format       string `json:"format,omitempty"` // jpg | png | wxgf | …
	Month        string `json:"month,omitempty"`  // YYYY-MM from the on-disk path
	OrigName     string `json:"original_name,omitempty"`
	SHA256       string `json:"sha256,omitempty"`          // content hash of the (decoded) file
	ArchiveAt    string `json:"archive_path,omitempty"`    // decoded, viewable file within the archive
	OriginalAt   string `json:"original_path,omitempty"`   // authentic source kept as provenance (e.g. the wxgf original when ArchiveAt is a transcoded JPEG)
	OriginalFmt  string `json:"original_format,omitempty"` // format of OriginalAt (e.g. "wxgf")
	Preview      string `json:"preview_path,omitempty"`    // JPEG preview, for wxgf originals that could not be transcoded
	CID          string `json:"cid,omitempty"`             // IPFS CID of the stored file on the node
	LePanURL     string `json:"lepan_url,omitempty"`       // durable https://lepan.org/ipfs/... link
	PreviewURL   string `json:"preview_url,omitempty"`     // LePan link for the JPEG preview (wxgf)
	BackupStatus string `json:"backup_status,omitempty"`   // pending | backed_up | missing
	Missing      bool   `json:"missing,omitempty"`         // not on disk when ingested
}

// ManifestMessage is one message as serialized into a conversation manifest.
type ManifestMessage struct {
	Seq        int64       `json:"seq"`
	Time       time.Time   `json:"time"`
	FromMe     bool        `json:"from_me"`
	Sender     string      `json:"sender,omitempty"`
	SenderID   string      `json:"sender_id,omitempty"`
	Type       int         `json:"type"`
	SubType    int         `json:"sub_type,omitempty"`
	Text       string      `json:"text,omitempty"`
	Media      *MediaEntry `json:"media,omitempty"`
	Attachment *Attachment `json:"attachment,omitempty"`
	// Items are the blocks of a rich message (a WeChat note), in order. Text
	// still carries the whole note's text for search and older clients.
	Items []NoteItem `json:"items,omitempty"`
}

// NoteItem is one block of a note: text, or a picture, video or file. The
// attachment is present only when the computer had the file; a block WeChat
// never downloaded keeps its kind and name so the apps can say so.
type NoteItem struct {
	Kind       string      `json:"kind"` // text, image, video, file, other
	Text       string      `json:"text,omitempty"`
	Name       string      `json:"name,omitempty"`
	Attachment *Attachment `json:"attachment,omitempty"`
}

// Attachment metadata lives only inside the encrypted chat catalog/months.
// Packs amortize upload cost while each original retains its own checksum.
type AttachmentPart struct {
	File   string `json:"file"`
	Offset int64  `json:"offset"`
	Size   int    `json:"size"`
}

type Attachment struct {
	ID                string            `json:"id"`
	Name              string            `json:"name"`
	Kind              string            `json:"kind"`
	Format            string            `json:"format"`
	OriginalName      string            `json:"original_name,omitempty"`
	OriginalExtension string            `json:"original_extension,omitempty"`
	MIMEType          string            `json:"mime_type,omitempty"`
	Size              int64             `json:"size"`
	SHA256            string            `json:"sha256"`
	MD5               string            `json:"md5,omitempty"`
	Parts             []*AttachmentPart `json:"parts"`
	ConversationID    string            `json:"conversation_id,omitempty"`
	ConversationIDs   []string          `json:"conversation_ids,omitempty"`
	ConversationTimes map[string]int64  `json:"conversation_times,omitempty"`
	Time              string            `json:"time,omitempty"`
	PreviewID         string            `json:"preview_id,omitempty"`
	Preview           *Attachment       `json:"preview,omitempty"`
	Thumbnail         *Attachment       `json:"thumbnail,omitempty"`
	RelativePath      string            `json:"relative_path,omitempty"`
}

// AvatarIndex is carried into the encrypted index, never uploaded as plaintext.
// It also names the account, so a person with several WeChat accounts can
// tell their backups apart.
type AvatarIndex struct {
	OwnerID       string
	OwnerName     string // the account's own nickname
	OwnerWeChatID string // the WeChat ID the account shows: its alias, else its wxid
	Images        map[string][]byte
}

func SenderID(username string) string {
	if username == "" {
		return ""
	}
	sum := sha256.Sum256([]byte(username))
	return hex.EncodeToString(sum[:])
}

// Conversation is the manifest for a single talker.
type Conversation struct {
	Talker      string            `json:"talker"`
	DisplayName string            `json:"display_name"`
	IsRoom      bool              `json:"is_room"`
	Avatar      []byte            `json:"avatar,omitempty"` // locally cached contact/group image
	UpdatedAt   time.Time         `json:"updated_at"`
	Messages    []ManifestMessage `json:"messages"`
	// Media is the conversation's downloaded attachments, enumerated from disk.
	// Local filenames are not recoverable from message rows, so media is a
	// per-conversation gallery rather than attached to individual messages.
	Media []MediaEntry `json:"media,omitempty"`
}

// manifestPath is the per-conversation file path (one file per talker).
func (a *Archive) manifestPath(talker string) string {
	sum := sha256.Sum256([]byte(talker))
	return filepath.Join(a.root, "conversations", hex.EncodeToString(sum[:])+".json")
}

// LoadConversation reads an existing conversation manifest or returns a fresh
// one.
func (a *Archive) LoadConversation(talker, display string, isRoom bool) (*Conversation, error) {
	p := a.manifestPath(talker)
	b, err := os.ReadFile(p)
	if os.IsNotExist(err) {
		return &Conversation{Talker: talker, DisplayName: display, IsRoom: isRoom}, nil
	}
	if err != nil {
		return nil, err
	}
	var c Conversation
	if err := json.Unmarshal(b, &c); err != nil {
		return nil, fmt.Errorf("archive: parsing manifest %q: %w", p, err)
	}
	c.DisplayName = display // refresh in case the remark/nickname changed
	return &c, nil
}

// Append adds a message to a conversation manifest in memory.
func (c *Conversation) Append(m model.Message, media *MediaEntry) {
	c.Messages = append(c.Messages, ManifestMessage{
		Seq:      m.Seq,
		Time:     m.Timestamp,
		FromMe:   m.FromMe,
		Sender:   m.SenderName,
		SenderID: SenderID(m.Sender),
		Type:     m.Type,
		SubType:  m.SubType,
		Text:     m.Text,
		Media:    media,
	})
}

// SaveConversation writes a conversation manifest atomically.
func (a *Archive) SaveConversation(c *Conversation) error {
	c.UpdatedAt = time.Now()
	b, err := json.MarshalIndent(c, "", "  ")
	if err != nil {
		return err
	}
	return atomicWrite(a.manifestPath(c.Talker), b)
}

func atomicWrite(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
