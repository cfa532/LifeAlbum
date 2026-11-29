package line

// Tier-2 LINE chat extraction: read the plaintext iOS Line.sqlite into the
// shared archive.Conversation model, so the existing chat-archive pipeline
// (chatarchive.Build + the chat-push transport) can package and ship it and the
// apps render LINE exactly like WeChat — accounts, chats, messages. This is the
// chat-organized backup; it supersedes the Tier-1 media bucket.
//
// Only person (1:1) and group chats are included; LINE's own channels are left
// out where they can be told apart. Conversation and sender IDs are hashed so
// the archive never exposes a raw LINE id. The DB is read with the `sqlite3`
// CLI (the DB is plaintext — no SQLCipher), matching the WeChat path's no-cgo
// approach.

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"wechat-ingester/internal/archive"
	"wechat-ingester/internal/chatarchive"
)

// msgMeta is one media message's metadata, as emitted by line_media_meta.py
// (keyed by ZMESSAGE.Z_PK). It carries the original filename for files and the
// media kind, so the Go side attaches media without parsing NSKeyedArchiver.
type msgMeta struct {
	PK   int64  `json:"pk"`
	ZID  string `json:"zid"`
	Type int    `json:"type"`
	Kind string `json:"kind"` // image|audio|sticker|file|other
	Name string `json:"name"` // original filename for files
	Size int64  `json:"size"` // original byte size for files (0 if unknown)
}

// loadMeta reads the media-metadata JSON (may be absent → empty map).
func loadMeta(path string) (map[int64]msgMeta, error) {
	m := map[int64]msgMeta{}
	if path == "" {
		return m, nil
	}
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return m, nil
	}
	if err != nil {
		return nil, err
	}
	var recs []msgMeta
	if err := json.Unmarshal(b, &recs); err != nil {
		return nil, err
	}
	for _, r := range recs {
		m[r.PK] = r
	}
	return m, nil
}

// Content types (ZMESSAGE.ZCONTENTTYPE) observed on iOS LINE. Values beyond
// text are confirmed against real data before relying on them; unknown types
// fall through to a text/other rendering so nothing is dropped.
const (
	lineText     = 0
	lineImage    = 1
	lineAudio    = 3
	lineSticker  = 7
	lineLocation = 17
)

// sqlRows runs one query and returns its rows as maps (sqlite3 -json).
func sqlRows(db, query string) ([]map[string]any, error) {
	out, err := exec.Command("sqlite3", "-json", db, query).Output()
	if err != nil {
		return nil, fmt.Errorf("line: sqlite3: %w", err)
	}
	if len(out) == 0 {
		return nil, nil
	}
	var rows []map[string]any
	if err := json.Unmarshal(out, &rows); err != nil {
		return nil, fmt.Errorf("line: parse sqlite json: %w", err)
	}
	return rows, nil
}

func str(v any) string {
	switch t := v.(type) {
	case string:
		return t
	case float64:
		return fmt.Sprintf("%.0f", t)
	case nil:
		return ""
	default:
		return fmt.Sprint(t)
	}
}

func num(v any) int64 {
	switch t := v.(type) {
	case float64:
		return int64(t)
	case string:
		var n int64
		fmt.Sscan(t, &n)
		return n
	default:
		return 0
	}
}

// hashID derives a stable, non-identifying id from a LINE mid. The archive
// format requires a full 64-hex (sha256) conversation/sender id.
func hashID(mid string) string {
	sum := sha256.Sum256([]byte("line:" + mid))
	return hex.EncodeToString(sum[:])
}

// ExtractChats reads Line.sqlite and writes archive.Conversation JSON files
// into <outDir>/conversations, one per included chat. unifiedGroupDB, when a
// readable UnifiedGroup.sqlite exists beside Line.sqlite, supplies group names.
// Media attachment is a later pass; this produces the conversation and message
// skeleton (text, sender, time, type).
func ExtractChats(lineDB, unifiedGroupDB, thumbDir, metaPath, filesDir, outDir string, media *chatarchive.MediaArchive) (conversations, messages int, err error) {
	users, err := userNames(lineDB)
	if err != nil {
		return 0, 0, err
	}
	senderByPK, err := userPKtoMID(lineDB)
	if err != nil {
		return 0, 0, err
	}
	groups, err := groupNames(unifiedGroupDB)
	if err != nil {
		return 0, 0, err
	}
	meta, err := loadMeta(metaPath)
	if err != nil {
		return 0, 0, err
	}
	pics, err := userPics(lineDB)
	if err != nil {
		return 0, 0, err
	}
	avatars := newAvatarFetcher()
	files := indexExportedFiles(filesDir)
	chats, err := sqlRows(lineDB, "select Z_PK, ZMID, ZTYPE from ZCHAT where ZMID is not null;")
	if err != nil {
		return 0, 0, err
	}
	convDir := filepath.Join(outDir, "conversations")
	if err := os.MkdirAll(convDir, 0o755); err != nil {
		return 0, 0, err
	}
	// Build every conversation in memory first. Media attachment parts get their
	// pack file names only when the media archive is flushed, and the parts are
	// shared pointers, so the conversations must be serialized AFTER that flush.
	var built []archive.Conversation
	for _, ch := range chats {
		mid := str(ch["ZMID"])
		if mid == "" {
			continue
		}
		isRoom := len(mid) > 0 && mid[0] != 'u' // u = 1:1 person; c/r/g = group
		name := users[mid]
		if isRoom {
			if g := groups[mid]; g != "" {
				name = g
			} else if name == "" {
				name = "Group"
			}
		}
		pk := num(ch["Z_PK"])
		conv, n, err := buildConversation(lineDB, pk, mid, name, isRoom, users, senderByPK, meta, thumbDir, files, media)
		if err != nil {
			return 0, 0, err
		}
		if n == 0 {
			continue
		}
		// A 1:1 chat shows the contact's profile picture; group pictures are not
		// exposed as a URL in LINE's DB, so a group keeps no avatar for now.
		if !isRoom {
			if pic := pics[mid]; pic != "" {
				conv.Avatar = avatars.get(pic)
			}
		}
		built = append(built, conv)
		messages += n
	}
	if media != nil {
		if err := media.Finish(); err != nil {
			return 0, 0, err
		}
	}
	for _, conv := range built {
		data, err := json.Marshal(conv)
		if err != nil {
			return 0, 0, err
		}
		// conv.Talker is hashID(mid): a stable, non-identifying file name.
		if err := os.WriteFile(filepath.Join(convDir, conv.Talker+".json"), data, 0o600); err != nil {
			return 0, 0, err
		}
		conversations++
	}
	return conversations, messages, nil
}

// buildConversation reads one chat's messages into an archive.Conversation.
func buildConversation(lineDB string, chatPK int64, mid, name string, isRoom bool, users map[string]string, senderMID map[int64]string, meta map[int64]msgMeta, thumbDir string, files *exportedFiles, media *chatarchive.MediaArchive) (archive.Conversation, int, error) {
	rows, err := sqlRows(lineDB, fmt.Sprintf(
		"select Z_PK, ZTIMESTAMP, ZCONTENTTYPE, ZSENDER, ZTEXT, ZID from ZMESSAGE where ZCHAT=%d order by ZTIMESTAMP asc;", chatPK))
	if err != nil {
		return archive.Conversation{}, 0, err
	}
	talker := hashID(mid)
	conv := archive.Conversation{Talker: talker, DisplayName: name, IsRoom: isRoom}
	var latest time.Time
	for _, r := range rows {
		ms := num(r["ZTIMESTAMP"]) // epoch milliseconds
		t := time.UnixMilli(ms)
		if t.After(latest) {
			latest = t
		}
		fromMe := r["ZSENDER"] == nil
		senderName := ""
		senderID := ""
		if !fromMe {
			smid := senderMID[num(r["ZSENDER"])]
			senderID = hashID(smid)
			senderName = users[smid]
		}
		pk := num(r["Z_PK"])
		msg := archive.ManifestMessage{
			Seq:      pk,
			Time:     t,
			FromMe:   fromMe,
			Sender:   senderName,
			SenderID: senderID,
			Type:     mapType(int(num(r["ZCONTENTTYPE"]))),
			Text:     str(r["ZTEXT"]),
		}
		attachMedia(&msg, meta[pk], talker, thumbDir, files, media, t)
		conv.Messages = append(conv.Messages, msg)
	}
	conv.UpdatedAt = latest
	return conv, len(conv.Messages), nil
}

// attachMedia fills in a media message: an image gets its thumbnail attached
// (when the backup extracted one for its id); files, voice and stickers get a
// readable marker in the text, since their bytes are not recovered in this pass
// (files/voice are end-to-end encrypted and may be expired). A caption already
// in the text is kept.
func attachMedia(msg *archive.ManifestMessage, md msgMeta, conversation, thumbDir string, files *exportedFiles, media *chatarchive.MediaArchive, when time.Time) {
	if md.Kind == "" {
		return
	}
	// Media messages often carry only a placeholder space (e.g. U+3000) as
	// their text; treat whitespace-only as empty so the marker shows.
	if strings.TrimSpace(msg.Text) == "" {
		msg.Text = ""
	}
	marker := func(s string) {
		if msg.Text == "" {
			msg.Text = s
		}
	}
	switch md.Kind {
	case "image":
		if media != nil && thumbDir != "" && md.ZID != "" {
			if data, err := os.ReadFile(filepath.Join(thumbDir, md.ZID+".thumb")); err == nil && len(data) > 0 {
				if att, aerr := media.AddBytes("line-thumb-"+md.ZID, data, md.ZID+".jpg", "image", "jpeg", conversation, when); aerr == nil {
					// The inline chat view renders attachment.preview; without
					// one the image only appears after opening full screen. We
					// have a single thumbnail, so it serves as both.
					if prev, perr := media.AddBytes("line-prev-"+md.ZID, data, md.ZID+".jpg", "preview", "jpeg", conversation, when); perr == nil {
						att.Preview = prev
					}
					msg.Attachment = att
					msg.Type = 1
					return
				}
			}
		}
		// No thumbnail available: render as a text marker, never a broken
		// image box (that needs Type 0, since the base type was image).
		marker("[Photo]")
		msg.Type = 0
	case "file":
		// LINE never writes a message file to disk in the clear (the iPhone
		// backup excludes it; the Mac cache keeps only an encrypted blob), so
		// real bytes come only from a file the user exported from LINE. When a
		// same-size export is found, attach it; otherwise keep an index marker
		// with the name so the record still shows what was sent.
		if att := attachExportedFile(media, files, md, conversation, when); att != nil {
			msg.Attachment = att
			msg.Type = 49 // file message, matching the archive/app file convention
			return
		}
		if md.Name != "" {
			marker("[File] " + md.Name)
		} else {
			marker("[File]")
		}
		msg.Type = 0
	case "audio":
		marker("[Voice message]")
		msg.Type = 0
	case "sticker":
		marker("[Sticker]")
		msg.Type = 0
	}
}

// exportedFiles indexes a folder of files the user exported from LINE, keyed by
// byte size. Size is the reliable fingerprint: exporting preserves a file's
// bytes, so its size is stable, whereas the OS rewrites the name on a collision
// (report.docx -> "report 2.docx") and a name alone can't prove identity. The
// original folder is kept for an exact-name fallback when LINE recorded no size.
type exportedFiles struct {
	dir    string
	bySize map[int64][]string
}

// indexExportedFiles lists filesDir (non-recursive) once, grouping files by size.
func indexExportedFiles(dir string) *exportedFiles {
	idx := &exportedFiles{dir: dir, bySize: map[int64][]string{}}
	if dir == "" {
		return idx
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return idx
	}
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		p := filepath.Join(dir, e.Name())
		idx.bySize[info.Size()] = append(idx.bySize[info.Size()], p)
	}
	return idx
}

// find returns the path of the exported file for this message, or "" if none.
// It matches on the exact byte size LINE recorded; when several exported files
// share that size, it prefers the one still named exactly as LINE recorded it,
// else the first (a same-size file the OS renamed on a collision is still it).
func (idx *exportedFiles) find(md msgMeta) string {
	if idx == nil {
		return ""
	}
	if md.Size > 0 {
		cands := idx.bySize[md.Size]
		if len(cands) == 1 {
			return cands[0]
		}
		if len(cands) > 1 {
			for _, p := range cands {
				if filepath.Base(p) == md.Name {
					return p
				}
			}
			return cands[0]
		}
		return ""
	}
	// Older metadata without a size: fall back to an exact-name lookup.
	if md.Name == "" || idx.dir == "" {
		return ""
	}
	p := filepath.Join(idx.dir, md.Name)
	if info, err := os.Stat(p); err == nil && !info.IsDir() {
		return p
	}
	return ""
}

// attachExportedFile attaches the real bytes of a file the user exported from
// LINE, located by size (see exportedFiles). The attachment keeps the original
// LINE filename for display, not the possibly-renamed export. Returns nil when
// no match is found (the caller then keeps an index-only marker).
func attachExportedFile(media *chatarchive.MediaArchive, files *exportedFiles, md msgMeta, conversation string, when time.Time) *archive.Attachment {
	if media == nil || files == nil {
		return nil
	}
	path := files.find(md)
	if path == "" {
		return nil
	}
	data, err := os.ReadFile(path)
	if err != nil || len(data) == 0 {
		return nil
	}
	name := md.Name
	if name == "" {
		name = filepath.Base(path)
	}
	ext := strings.ToLower(strings.TrimPrefix(filepath.Ext(name), "."))
	att, err := media.AddBytes(fmt.Sprintf("line-file-%d", md.PK), data, name, "file", ext, conversation, when)
	if err != nil {
		return nil
	}
	att.OriginalName = name
	att.OriginalExtension = ext
	return att
}

// mapType turns a LINE content type into the archive's message type. Text and
// unknown types render as text; media types get a non-zero type the apps treat
// as an attachment-bearing message (media bytes are attached in a later pass).
func mapType(contentType int) int {
	switch contentType {
	case lineText, lineLocation:
		return 0
	case lineImage:
		return 1
	case lineAudio:
		return 3
	case lineSticker:
		return 7
	default:
		return 0
	}
}

// userNames maps a user mid to the best available display name.
func userNames(db string) (map[string]string, error) {
	rows, err := sqlRows(db,
		"select ZMID, coalesce(nullif(ZCUSTOMNAME,''), nullif(ZADDRESSBOOKNAME,''), nullif(ZNAME,''), '') name from ZUSER where ZMID is not null;")
	if err != nil {
		return nil, err
	}
	m := map[string]string{}
	for _, r := range rows {
		m[str(r["ZMID"])] = str(r["name"])
	}
	return m, nil
}

// userPics maps a user mid to its profile-picture path (ZPICTUREURL), a path
// like "/0h…" or "/r/talk/p/u…" that LINE serves from its public image CDN.
func userPics(db string) (map[string]string, error) {
	rows, err := sqlRows(db, "select ZMID, coalesce(ZPICTUREURL,'') p from ZUSER where ZMID is not null and ZPICTUREURL is not null and ZPICTUREURL<>'';")
	if err != nil {
		return nil, err
	}
	m := map[string]string{}
	for _, r := range rows {
		m[str(r["ZMID"])] = str(r["p"])
	}
	return m, nil
}

// avatarFetcher downloads LINE profile pictures from the public image CDN,
// caching by path so a contact shared across chats is fetched once. Profile
// pictures are public (no auth), and the "/preview" variant is a small (~10 KB)
// thumbnail, the right size for a chat-list avatar.
type avatarFetcher struct {
	client *http.Client
	cache  map[string][]byte
}

func newAvatarFetcher() *avatarFetcher {
	return &avatarFetcher{client: &http.Client{Timeout: 15 * time.Second}, cache: map[string][]byte{}}
}

// get returns the avatar bytes for a ZPICTUREURL path, or nil when it is empty
// or cannot be fetched. A missing avatar is never fatal: the chat simply shows
// no picture, exactly as before.
func (a *avatarFetcher) get(picPath string) []byte {
	if a == nil || picPath == "" {
		return nil
	}
	if v, ok := a.cache[picPath]; ok {
		return v
	}
	data := a.download(picPath)
	a.cache[picPath] = data // cache misses too, so a dead path is not retried
	return data
}

func (a *avatarFetcher) download(picPath string) []byte {
	url := "https://obs.line-scdn.net" + picPath + "/preview"
	resp, err := a.client.Get(url)
	if err != nil {
		return nil
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20)) // 1 MiB ceiling
	if err != nil || len(data) == 0 {
		return nil
	}
	return data
}

// userPKtoMID maps ZUSER.Z_PK to its mid, for resolving ZMESSAGE.ZSENDER.
func userPKtoMID(db string) (map[int64]string, error) {
	rows, err := sqlRows(db, "select Z_PK, ZMID from ZUSER where ZMID is not null;")
	if err != nil {
		return nil, err
	}
	m := map[int64]string{}
	for _, r := range rows {
		m[num(r["Z_PK"])] = str(r["ZMID"])
	}
	return m, nil
}

// groupNames maps a group chat mid to its name from UnifiedGroup.sqlite, when
// that sibling DB is present and readable.
func groupNames(db string) (map[string]string, error) {
	m := map[string]string{}
	if db == "" {
		return m, nil
	}
	if _, err := os.Stat(db); err != nil {
		return m, nil
	}
	rows, err := sqlRows(db, "select ZID, coalesce(ZNAME,'') name from ZUNIFIEDGROUP where ZID is not null;")
	if err != nil {
		return m, nil // group names are best-effort
	}
	for _, r := range rows {
		m[str(r["ZID"])] = str(r["name"])
	}
	return m, nil
}
