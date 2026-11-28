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
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"wechat-ingester/internal/archive"
)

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
func ExtractChats(lineDB, unifiedGroupDB, outDir string) (conversations, messages int, err error) {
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
	chats, err := sqlRows(lineDB, "select Z_PK, ZMID, ZTYPE from ZCHAT where ZMID is not null;")
	if err != nil {
		return 0, 0, err
	}
	convDir := filepath.Join(outDir, "conversations")
	if err := os.MkdirAll(convDir, 0o755); err != nil {
		return 0, 0, err
	}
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
		conv, n, err := buildConversation(lineDB, pk, mid, name, isRoom, users, senderByPK)
		if err != nil {
			return 0, 0, err
		}
		if n == 0 {
			continue
		}
		data, err := json.Marshal(conv)
		if err != nil {
			return 0, 0, err
		}
		if err := os.WriteFile(filepath.Join(convDir, hashID(mid)+".json"), data, 0o600); err != nil {
			return 0, 0, err
		}
		conversations++
		messages += n
	}
	return conversations, messages, nil
}

// buildConversation reads one chat's messages into an archive.Conversation.
func buildConversation(lineDB string, chatPK int64, mid, name string, isRoom bool, users map[string]string, senderMID map[int64]string) (archive.Conversation, int, error) {
	rows, err := sqlRows(lineDB, fmt.Sprintf(
		"select Z_PK, ZTIMESTAMP, ZCONTENTTYPE, ZSENDER, ZTEXT, ZID from ZMESSAGE where ZCHAT=%d order by ZTIMESTAMP asc;", chatPK))
	if err != nil {
		return archive.Conversation{}, 0, err
	}
	conv := archive.Conversation{Talker: hashID(mid), DisplayName: name, IsRoom: isRoom}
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
		conv.Messages = append(conv.Messages, archive.ManifestMessage{
			Seq:      num(r["Z_PK"]),
			Time:     t,
			FromMe:   fromMe,
			Sender:   senderName,
			SenderID: senderID,
			Type:     mapType(int(num(r["ZCONTENTTYPE"]))),
			Text:     str(r["ZTEXT"]),
		})
	}
	conv.UpdatedAt = latest
	return conv, len(conv.Messages), nil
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
