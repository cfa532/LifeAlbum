// Package wechat is the WeChat source for the ingester: it decrypts an account's
// WeChat 4.x databases and extracts conversations into the shared archive model.
// Other IM apps become sibling source packages behind the same shape.
package wechat

import (
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/klauspost/compress/zstd"

	"wechat-ingester/internal/archive"
	"wechat-ingester/internal/db"
	"wechat-ingester/internal/lepan"
	"wechat-ingester/internal/model"
)

var zdec, _ = zstd.NewReader(nil)

const sysType = 10000

var mediaType = map[int]model.MediaKind{
	3: model.KindImage, 34: model.KindVoice, 43: model.KindVideo,
	47: model.KindEmoji, 49: model.KindFile,
}
var typeLabel = map[int]string{
	1: "text", 3: "image", 34: "voice", 43: "video", 47: "sticker", 49: "appmsg",
}

// Summary reports what an extraction produced.
type Summary struct {
	Conversations int
	Messages      int
	MediaPending  int
}

// LoadKeyMap reads wxkey's config.json (salt-hex -> key-hex) into salt->key.
func LoadKeyMap(path string) (map[string][]byte, error) {
	var cfg struct {
		Keys map[string]string `json:"keys"`
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(b, &cfg); err != nil {
		return nil, fmt.Errorf("wechat: parsing key map %q: %w", path, err)
	}
	m := map[string][]byte{}
	for salt, k := range cfg.Keys {
		if kb, err := hex.DecodeString(k); err == nil && len(kb) == 32 {
			m[salt] = kb
		}
	}
	if len(m) == 0 {
		return nil, fmt.Errorf("wechat: no usable keys in %q", path)
	}
	return m, nil
}

func md5hex(s string) string {
	h := md5.Sum([]byte(s))
	return hex.EncodeToString(h[:])
}

// decryptWithMap decrypts src to dst using the key whose salt matches src's
// 16-byte header salt.
func decryptWithMap(src, dst string, keys map[string][]byte) error {
	f, err := os.Open(src)
	if err != nil {
		return err
	}
	salt := make([]byte, 16)
	_, err = f.Read(salt)
	f.Close()
	if err != nil {
		return err
	}
	k, ok := keys[hex.EncodeToString(salt)]
	if !ok {
		return fmt.Errorf("wechat: no key for %s (salt %x)", filepath.Base(src), salt)
	}
	return db.DecryptToFile(src, dst, k)
}

// Extract decrypts contact.db + every message_*.db under dbDir with the salt->key
// map, extracts conversations into archiveRoot manifests, and records each
// attachment for LePan backup (Pending leaves it local/pending). owner is the
// account wxid for self-message detection. since holds per-conversation
// high-water sort_seq for incremental runs (nil = full).
func Extract(dbDir, msgDir string, keys map[string][]byte, owner, archiveRoot string, lep lepan.Backend, since map[string]int64) (*Summary, error) {
	if since == nil {
		since = map[string]int64{}
	}
	work, err := os.MkdirTemp("", "wechat-x-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(work)

	// contacts
	cdst := filepath.Join(work, "contact.db")
	if err := decryptWithMap(filepath.Join(dbDir, "contact", "contact.db"), cdst, keys); err != nil {
		return nil, err
	}
	contacts, err := loadContacts(cdst)
	if err != nil {
		return nil, err
	}
	hash2user := make(map[string]string, len(contacts))
	for u := range contacts {
		hash2user[md5hex(u)] = u
	}

	arc, err := archive.Open(archiveRoot)
	if err != nil {
		return nil, err
	}

	// gather messages per conversation across all message DBs
	msgDbs, _ := filepath.Glob(filepath.Join(dbDir, "message", "message_*.db"))
	sort.Strings(msgDbs)
	perConv := map[string][]model.Message{}

	for _, src := range msgDbs {
		base := filepath.Base(src)
		if strings.Contains(base, "fts") {
			continue
		}
		dst := filepath.Join(work, base)
		if err := decryptWithMap(src, dst, keys); err != nil {
			return nil, err
		}
		n2 := loadName2Id(dst)
		tables, err := db.Query(dst, `SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'Msg\_%' ESCAPE '\'`)
		if err != nil {
			return nil, err
		}
		for _, t := range tables {
			tn, _ := t["name"].(string)
			suffix := strings.TrimPrefix(tn, "Msg_")
			rows, err := db.Query(dst, fmt.Sprintf(
				`SELECT sort_seq, create_time, status, local_type, real_sender_id, `+
					`hex(message_content) AS mc, WCDB_CT_message_content AS flag FROM "%s"`, tn))
			if err != nil {
				return nil, err
			}
			for _, r := range rows {
				seq := toInt(r["sort_seq"])
				if seq <= since[suffix] {
					continue
				}
				lt := int(toInt(r["local_type"]))
				if lt == sysType {
					continue
				}
				sid := toInt(r["real_sender_id"])
				fromMe := sid == 0 || n2[sid] == owner
				text := ""
				if _, isMedia := mediaType[lt]; !isMedia {
					text = decodeContent(r["mc"], int(toInt(r["flag"])))
				}
				sender := owner
				if !fromMe {
					if u, ok := n2[sid]; ok {
						sender = u
					} else if u := hash2user[suffix]; u != "" {
						sender = u
					}
				}
				perConv[suffix] = append(perConv[suffix], model.Message{
					Seq:        seq,
					Timestamp:  time.Unix(toInt(r["create_time"]), 0),
					FromMe:     fromMe,
					SenderName: displayName(contacts, sender),
					Type:       lt,
					Text:       text,
					Talker:     suffix,
				})
			}
		}
	}

	sum := &Summary{}
	for suffix, msgs := range perConv {
		talker := hash2user[suffix]
		if talker == "" {
			talker = suffix
		}
		disp := displayName(contacts, talker)
		isRoom := strings.HasSuffix(talker, "@chatroom")
		conv, err := arc.LoadConversation(talker, disp, isRoom)
		if err != nil {
			return nil, err
		}
		sort.Slice(msgs, func(i, j int) bool { return msgs[i].Seq < msgs[j].Seq })
		for _, m := range msgs {
			var entry *archive.MediaEntry
			if kind, ok := mediaType[m.Type]; ok {
				// v1: record the attachment for backup; file resolution,
				// .dat image decode, and LePan upload are the next phase.
				entry = &archive.MediaEntry{Kind: string(kind), BackupStatus: lepan.StatusPending}
				sum.MediaPending++
			}
			conv.Append(m, entry)
			sum.Messages++
		}
		if err := arc.SaveConversation(conv); err != nil {
			return nil, err
		}
		sum.Conversations++
	}
	_ = lep // backup wiring lands in the next phase (needs live node + image key)
	return sum, nil
}

// --- small helpers ---

func loadContacts(contactDB string) (map[string]contactInfo, error) {
	rows, err := db.Query(contactDB, "SELECT username, alias, nick_name, remark FROM contact")
	if err != nil {
		return nil, err
	}
	m := map[string]contactInfo{}
	for _, r := range rows {
		u, _ := r["username"].(string)
		if u == "" {
			continue
		}
		m[u] = contactInfo{
			alias:  str(r["alias"]),
			nick:   str(r["nick_name"]),
			remark: str(r["remark"]),
		}
	}
	return m, nil
}

type contactInfo struct{ alias, nick, remark string }

func displayName(contacts map[string]contactInfo, user string) string {
	if c, ok := contacts[user]; ok {
		switch {
		case c.remark != "":
			return c.remark
		case c.nick != "":
			return c.nick
		case c.alias != "":
			return c.alias
		}
	}
	return user
}

func loadName2Id(messageDB string) map[int64]string {
	m := map[int64]string{}
	rows, err := db.Query(messageDB, "SELECT rowid AS rid, user_name FROM Name2Id")
	if err != nil {
		return m
	}
	for _, r := range rows {
		m[toInt(r["rid"])] = str(r["user_name"])
	}
	return m
}

// decodeContent turns hex(message_content) back into text, decompressing ZSTD
// when the compression flag is 4.
func decodeContent(hexval any, flag int) string {
	h := str(hexval)
	if h == "" {
		return ""
	}
	raw, err := hex.DecodeString(h)
	if err != nil {
		return ""
	}
	if flag == 4 {
		out, err := zdec.DecodeAll(raw, nil)
		if err != nil {
			return ""
		}
		return string(out)
	}
	return string(raw)
}

func toInt(v any) int64 {
	switch n := v.(type) {
	case float64:
		return int64(n)
	case int64:
		return n
	case int:
		return int64(n)
	case json.Number:
		i, _ := n.Int64()
		return i
	}
	return 0
}

func str(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	return ""
}
