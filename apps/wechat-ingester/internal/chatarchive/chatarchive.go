// Package chatarchive writes and uploads the encrypted chat archive the LePan
// apps read (docs/LIFEDRIVE_WECHAT_INGESTER.md §8a):
//
//	<account>/key.json
//	<account>/index.json.enc
//	<account>/chats/<conversation id>/<YYYY-MM>.json.enc
//
// Build runs on the computer: the archive is encrypted there with a key
// derived from the user's chat-backup password, so the node receives only
// ciphertext and never the WeChat database keys. Upload runs on the node and
// places the files in the user's backup area as an enrolled device.
package chatarchive

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	"wechat-ingester/internal/archive"
)

const (
	iterations = 600000
	checkText  = "lepan chat archive"
	magic      = "LPC1"
)

// KeyFile is the plaintext key.json.
type KeyFile struct {
	Version    int    `json:"version"`
	KDF        string `json:"kdf"`
	Iterations int    `json:"iterations"`
	Salt       string `json:"salt"`
	Check      string `json:"check"`
}

// LoadOrCreateKey returns the archive key for password. The key.json at path is
// reused across runs so phones that already unlocked the archive keep working;
// a wrong password is refused rather than replacing it.
func LoadOrCreateKey(path, password string) ([]byte, []byte, error) {
	if password == "" {
		return nil, nil, errors.New("chatarchive: empty password")
	}
	if b, err := os.ReadFile(path); err == nil {
		var kf KeyFile
		if err := json.Unmarshal(b, &kf); err != nil {
			return nil, nil, fmt.Errorf("chatarchive: %s: %w", path, err)
		}
		salt, err := base64.StdEncoding.DecodeString(kf.Salt)
		check, err2 := base64.StdEncoding.DecodeString(kf.Check)
		if err != nil || err2 != nil || kf.KDF != "pbkdf2-sha256" {
			return nil, nil, fmt.Errorf("chatarchive: %s is not a supported key file", path)
		}
		key, err := pbkdf2.Key(sha256.New, password, salt, kf.Iterations, 32)
		if err != nil {
			return nil, nil, err
		}
		if got, err := Open(key, "key-check", check); err != nil || string(got) != checkText {
			return nil, nil, errors.New("chatarchive: wrong chat-backup password for this archive")
		}
		return key, b, nil
	} else if !os.IsNotExist(err) {
		return nil, nil, err
	}
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return nil, nil, err
	}
	key, err := pbkdf2.Key(sha256.New, password, salt, iterations, 32)
	if err != nil {
		return nil, nil, err
	}
	check, err := Seal(key, "key-check", []byte(checkText))
	if err != nil {
		return nil, nil, err
	}
	b, err := json.Marshal(KeyFile{Version: 1, KDF: "pbkdf2-sha256", Iterations: iterations,
		Salt: base64.StdEncoding.EncodeToString(salt), Check: base64.StdEncoding.EncodeToString(check)})
	if err != nil {
		return nil, nil, err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, nil, err
	}
	if err := os.WriteFile(path, b, 0o600); err != nil {
		return nil, nil, err
	}
	return key, b, nil
}

// Seal encrypts plain as "LPC1" ‖ nonce ‖ AES-256-GCM(plain) ‖ tag, bound to
// name (the file's path relative to the account folder, without .enc).
func Seal(key []byte, name string, plain []byte) ([]byte, error) {
	gcm, err := newGCM(key)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	out := append([]byte(magic), nonce...)
	return gcm.Seal(out, nonce, plain, []byte(name)), nil
}

func Open(key []byte, name string, data []byte) ([]byte, error) {
	gcm, err := newGCM(key)
	if err != nil {
		return nil, err
	}
	if len(data) < len(magic)+gcm.NonceSize()+gcm.Overhead() || string(data[:len(magic)]) != magic {
		return nil, errors.New("chatarchive: not an archive file")
	}
	data = data[len(magic):]
	return gcm.Open(nil, data[:gcm.NonceSize()], data[gcm.NonceSize():], []byte(name))
}

func newGCM(key []byte) (cipher.AEAD, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

// tag identifies a file's plaintext without revealing it, so the node can skip
// files that did not change (each upload is freshly encrypted, so ciphertext
// always differs).
func tag(key []byte, name string, plain []byte) string {
	m := hmac.New(sha256.New, key)
	m.Write([]byte(name))
	m.Write([]byte{0})
	m.Write(plain)
	return hex.EncodeToString(m.Sum(nil))
}

// Manifest is written beside the archive files (plaintext, not uploaded).
type Manifest struct {
	KeyFingerprint   string           `json:"key_fingerprint,omitempty"`
	DeletionRevision int64            `json:"deletion_revision,omitempty"`
	DeletionCutoffs  map[string]int64 `json:"-"`
	Version          int              `json:"version"`
	App              string           `json:"app"`
	Account          string           `json:"account"`
	Computer         string           `json:"computer,omitempty"` // the capturing computer's hostname, for status.json
	Conversations    int              `json:"conversations"`
	Messages         int              `json:"messages"`
	Files            []File           `json:"files"`
	Delta            bool             `json:"delta,omitempty"`
	Attachments      int              `json:"attachments,omitempty"`
	AttachmentBytes  int64            `json:"attachment_bytes,omitempty"`
	Partial          bool             `json:"partial,omitempty"`
}

type File struct {
	Path string `json:"path"` // relative to the account folder, with .enc where encrypted
	Tag  string `json:"tag"`
	// Released marks a pack this computer no longer holds because the node has
	// it. It guides local staging only and is never written to a manifest.
	Released bool `json:"-"`
}

// AccountFolder names an account without revealing its WeChat ID.
func AccountFolder(app, owner string) string {
	sum := sha256.Sum256([]byte(app + ":" + owner))
	return hex.EncodeToString(sum[:8])
}

type indexEntry struct {
	ID          string   `json:"id"`
	Name        string   `json:"name"`
	IsRoom      bool     `json:"is_room"`
	LastTime    string   `json:"last_time,omitempty"`
	LastPreview string   `json:"last_preview"`
	Messages    int      `json:"messages"`
	Months      []string `json:"months"`
	Avatar      []byte   `json:"avatar,omitempty"` // base64 inside the encrypted index only
}

type monthMessage struct {
	Time       string              `json:"time"`
	FromMe     bool                `json:"from_me"`
	Sender     string              `json:"sender,omitempty"`
	SenderID   string              `json:"sender_id,omitempty"`
	Type       int                 `json:"type"`
	SubType    int                 `json:"sub_type,omitempty"`
	Text       string              `json:"text,omitempty"`
	Attachment *archive.Attachment `json:"attachment,omitempty"`
	Items      []archive.NoteItem  `json:"items,omitempty"`
}

// Build encrypts the conversation manifests under archiveRoot (as written by
// wechat.Extract) into outDir, with keyFile copied as key.json.
func Build(archiveRoot, outDir, app, owner, computer string, key, keyFile []byte, avatars ...archive.AvatarIndex) (*Manifest, error) {
	paths, err := filepath.Glob(filepath.Join(archiveRoot, "conversations", "*.json"))
	if err != nil {
		return nil, err
	}
	sort.Strings(paths)
	m := &Manifest{Version: 1, App: app, Account: AccountFolder(app, owner), Computer: computer}
	fingerprint := sha256.Sum256(keyFile)
	m.KeyFingerprint = hex.EncodeToString(fingerprint[:])
	write := func(name string, plain []byte, encrypt bool) error {
		rel, data := name, plain
		if encrypt {
			rel = name + ".enc"
			if data, err = Seal(key, name, plain); err != nil {
				return err
			}
		}
		dest := filepath.Join(outDir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(dest), 0o700); err != nil {
			return err
		}
		if err := os.WriteFile(dest, data, 0o600); err != nil {
			return err
		}
		m.Files = append(m.Files, File{Path: rel, Tag: tag(key, name, plain)})
		return nil
	}
	if err := write("key.json", keyFile, false); err != nil {
		return nil, err
	}
	var index []indexEntry
	for _, p := range paths {
		b, err := os.ReadFile(p)
		if err != nil {
			return nil, err
		}
		var c archive.Conversation
		if err := json.Unmarshal(b, &c); err != nil {
			return nil, fmt.Errorf("chatarchive: %s: %w", p, err)
		}
		if len(c.Messages) == 0 {
			continue
		}
		id := strings.TrimSuffix(filepath.Base(p), ".json")
		sort.SliceStable(c.Messages, func(i, j int) bool { return c.Messages[i].Seq < c.Messages[j].Seq })
		months := map[string][]monthMessage{}
		for _, msg := range c.Messages {
			month := msg.Time.Local().Format("2006-01")
			months[month] = append(months[month], monthMessage{Time: msg.Time.Format(time.RFC3339), FromMe: msg.FromMe,
				Sender: msg.Sender, SenderID: msg.SenderID, Type: msg.Type, SubType: msg.SubType, Text: msg.Text, Attachment: msg.Attachment, Items: msg.Items})
		}
		names := make([]string, 0, len(months))
		for month, msgs := range months {
			names = append(names, month)
			plain, err := json.Marshal(map[string]any{"messages": msgs})
			if err != nil {
				return nil, err
			}
			if err := write("chats/"+id+"/"+month+".json", plain, true); err != nil {
				return nil, err
			}
		}
		sort.Sort(sort.Reverse(sort.StringSlice(names)))
		last := c.Messages[len(c.Messages)-1]
		index = append(index, indexEntry{ID: id, Name: c.DisplayName, IsRoom: c.IsRoom, LastTime: last.Time.Format(time.RFC3339),
			LastPreview: preview(last), Messages: len(c.Messages), Months: names, Avatar: c.Avatar})
		m.Conversations++
		m.Messages += len(c.Messages)
	}
	indexFile := map[string]any{"version": 1, "app": app, "account": m.Account, "conversations": index}
	if len(avatars) > 0 {
		avatarFile, err := json.Marshal(map[string]any{"version": 1, "avatars": avatars[0].Images})
		if err != nil {
			return nil, err
		}
		if err = write("avatars.json", avatarFile, true); err != nil {
			return nil, err
		}
		// Chat metadata changes frequently. Avatar bytes have their own stable
		// encrypted object and are transferred only when an image changes.
		for i := range index {
			index[i].Avatar = nil
		}
		indexFile["owner_id"] = avatars[0].OwnerID
		indexFile["owner_name"] = avatars[0].OwnerName
		indexFile["owner_wechat_id"] = avatars[0].OwnerWeChatID
		// The account's own small image travels with its name, so a phone can
		// label the backup without fetching every contact's avatar.
		indexFile["owner_avatar"] = avatars[0].Images[avatars[0].OwnerID]
		indexFile["avatars_file"] = "avatars.json"
		indexFile["avatars_tag"] = tag(key, "avatars.json", avatarFile)
	}
	plain, err := json.Marshal(indexFile)
	if err != nil {
		return nil, err
	}
	if err := write("index.json", plain, true); err != nil {
		return nil, err
	}
	b, err := json.MarshalIndent(m, "", " ")
	if err != nil {
		return nil, err
	}
	return m, os.WriteFile(filepath.Join(outDir, "manifest.json"), b, 0o600)
}

// preview is the last message's readable text; media and calls have none here
// and the apps show the list row without it.
func preview(m archive.ManifestMessage) string {
	if m.Type != 1 && m.Type != 49 {
		return ""
	}
	r := []rune(strings.Join(strings.Fields(namedSender(m)), " "))
	if len(r) > 80 {
		r = r[:80]
	}
	return string(r)
}

// namedSender is a group text with its "<sender id>:" first line, which WeChat
// stores before group messages, replaced by the sender's display name. The
// rule is the apps' (bubbleText): the line names this message's sender.
func namedSender(m archive.ManifestMessage) string {
	line, rest, found := strings.Cut(m.Text, "\n")
	line = strings.TrimSpace(line)
	if m.Type != 1 || !found || !strings.HasSuffix(line, ":") || len([]rune(line)) > 256 {
		return m.Text
	}
	user := strings.TrimSuffix(line, ":")
	if !strings.HasPrefix(user, "wxid_") && user != m.Sender && archive.SenderID(user) != m.SenderID {
		return m.Text
	}
	if m.Sender == "" {
		return user + ": " + rest
	}
	return m.Sender + ": " + rest
}

var (
	accountRE = regexp.MustCompile(`^[0-9a-f]{16}$`)
	fileRE    = regexp.MustCompile(`^(key\.json|index\.json\.enc|avatars\.json\.enc|attachments\.json\.enc|media/[0-9a-f]{64}\.bin\.enc|chats/[0-9a-f]{64}/[0-9]{4}-[0-9]{2}\.json\.enc)$`)
	tagRE     = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

// ReadManifest loads and validates a received manifest: only the archive's own
// file names are accepted, so a bundle cannot write elsewhere in the drive.
func ReadManifest(dir string) (*Manifest, error) {
	b, err := os.ReadFile(filepath.Join(dir, "manifest.json"))
	if err != nil {
		return nil, fmt.Errorf("chatarchive: bundle has no manifest.json: %w", err)
	}
	var m Manifest
	if err := json.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	if err := ValidateManifest(&m); err != nil {
		return nil, err
	}
	for _, f := range m.Files {
		if _, err := os.Stat(filepath.Join(dir, filepath.FromSlash(f.Path))); err != nil && !(m.Delta && os.IsNotExist(err)) {
			return nil, fmt.Errorf("chatarchive: %s missing from bundle", f.Path)
		}
	}
	return &m, nil
}

func ValidateManifest(m *Manifest) error {
	if m.Version != 1 || (m.App != "WeChat" && m.App != "LINE") || !accountRE.MatchString(m.Account) {
		return errors.New("chatarchive: unsupported manifest")
	}
	seen := map[string]bool{}
	for _, f := range m.Files {
		if !fileRE.MatchString(f.Path) || !tagRE.MatchString(f.Tag) || seen[f.Path] {
			return fmt.Errorf("chatarchive: unexpected or duplicate file %q in manifest", f.Path)
		}
		seen[f.Path] = true
	}
	return nil
}
