// Package wechat is the WeChat source for the ingester: it decrypts an account's
// WeChat 4.x databases and extracts conversations into the shared archive model.
// Other IM apps become sibling source packages behind the same shape.
package wechat

import (
	"crypto/md5"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"io/fs"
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

// mediaType marks message types whose message_content is media XML, not text.
var mediaType = map[int]bool{3: true, 34: true, 43: true, 47: true, 49: true}

// appMsgType is the appmsg family (replies, links, files, mini programs, …).
const appMsgType = 49

// appMsgTitle returns an appmsg's readable text: <title> (reply text, link
// title, file name), else <des> (notes, subtype 24), else <textannouncement>
// (group announcements, subtype 87). A shared link (appmsg type 5) also
// carries its <url> on the last line, so the apps can show where it points.
// Group-chat content is prefixed with "<sender>:\n" before the XML.
func appMsgTitle(content string) string {
	i := strings.Index(content, "<")
	if i < 0 {
		return ""
	}
	var m struct {
		AppMsg struct {
			Type         int    `xml:"type"`
			Title        string `xml:"title"`
			Des          string `xml:"des"`
			URL          string `xml:"url"`
			Announcement string `xml:"textannouncement"`
		} `xml:"appmsg"`
	}
	if err := xml.Unmarshal([]byte(content[i:]), &m); err != nil {
		return ""
	}
	text := ""
	for _, s := range []string{m.AppMsg.Title, m.AppMsg.Des, m.AppMsg.Announcement} {
		if s = strings.TrimSpace(s); s != "" {
			text = s
			break
		}
	}
	if url := strings.TrimSpace(m.AppMsg.URL); m.AppMsg.Type == 5 && url != "" && url != text {
		if text == "" {
			return url
		}
		return text + "\n" + url
	}
	return text
}

// ImageKey is the per-account image .dat key material from `wxkey image-key`.
type ImageKey struct {
	AES []byte // 16-byte header AES key
	XOR byte   // single-byte tail key
}

// Summary reports what an extraction produced.
type Summary struct {
	Conversations      int
	Messages           int
	Avatars            int                 // contact/group avatars included in the encrypted chat index
	AvatarIndex        archive.AvatarIndex `json:"-"`
	MediaStored        int                 // files decoded + stored
	MediaWxgf          int                 // stored as wxgf (preview only until converted)
	Attachments        int
	AttachmentBytes    int64
	MissingAttachments int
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

// isMessageShard reports whether base is message_<N>.db.
func isMessageShard(base string) bool {
	n := strings.TrimSuffix(strings.TrimPrefix(base, "message_"), ".db")
	if n == "" || len(n) == len(base) {
		return false
	}
	for _, c := range n {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// Extract decrypts contact.db + every message_<N>.db under dbDir with the salt->key
// map, writes per-conversation manifests to archiveRoot, and for each
// conversation enumerates its downloaded media from disk (decoding image .dat
// with img) into the manifest's media gallery. owner is the account wxid for
// self-message detection. since holds per-conversation high-water sort_seq.
func Extract(dbDir, msgDir string, keys map[string][]byte, owner, archiveRoot string, lep lepan.Backend, since map[string]int64, img ImageKey, ffmpegBin string, attachmentStores ...AttachmentStore) (*Summary, error) {
	if since == nil {
		since = map[string]int64{}
	}
	work, err := os.MkdirTemp("", "wechat-x-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(work)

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
	var capture *attachmentCapture
	if len(attachmentStores) > 0 && attachmentStores[0] != nil {
		capture, err = newAttachmentCapture(dbDir, work, keys, hash2user, attachmentStores[0], img, ffmpegBin)
		if err != nil {
			return nil, err
		}
	}
	messageAttachments := map[string]map[int64]*archive.Attachment{}
	noteBlocks := map[string]map[int64][]archive.NoteItem{}

	arc, err := archive.Open(archiveRoot)
	if err != nil {
		return nil, err
	}

	msgDbs, _ := filepath.Glob(filepath.Join(dbDir, "message", "message_*.db"))
	sort.Strings(msgDbs)
	perConv := map[string][]model.Message{}

	for _, src := range msgDbs {
		base := filepath.Base(src)
		// Only the numbered shards hold Msg_<md5> tables; message_fts.db and
		// message_resource.db share the prefix and are not read (and may have
		// no key in the map).
		if !isMessageShard(base) {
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
			extra := ""
			if capture != nil {
				extra = ",server_id,hex(packed_info_data) AS packed"
			}
			rows, err := db.Query(dst, fmt.Sprintf(
				`SELECT sort_seq, create_time, status, local_type, real_sender_id, `+
					`hex(message_content) AS mc, WCDB_CT_message_content AS flag%s FROM "%s"`, extra, tn))
			if err != nil {
				return nil, err
			}
			for _, r := range rows {
				ct := toInt(r["create_time"])
				talker := hash2user[suffix]
				if talker == "" {
					talker = suffix
				}
				if len(attachmentStores) > 0 {
					if policy, ok := attachmentStores[0].(interface{ AllowsChatMessage(string, time.Time) bool }); ok && !policy.AllowsChatMessage(archive.SenderID(talker), time.Unix(ct/msgTimeDiv(ct), 0)) {
						continue
					}
				}
				seq := toInt(r["sort_seq"])
				if seq <= since[suffix] {
					continue
				}
				// 4.x packs the appmsg subtype into the high 32 bits
				// (a quoted reply is 57<<32 | 49).
				raw := toInt(r["local_type"])
				lt, sub := int(raw&0xffffffff), int(raw>>32)
				if lt == sysType {
					continue
				}
				sid := toInt(r["real_sender_id"])
				fromMe := sid == 0 || n2[sid] == owner
				text := ""
				body := ""
				if capture != nil {
					body = decodeContent(r["mc"], int(toInt(r["flag"])))
				}
				if !mediaType[lt] {
					text = decodeContent(r["mc"], int(toInt(r["flag"])))
				} else if lt == appMsgType {
					content := decodeContent(r["mc"], int(toInt(r["flag"])))
					text = appMsgTitle(content)
					// A note's <des> is only its opening line; keep the whole
					// text, and its pictures, videos and files when captured.
					if sub == noteSubType {
						if items := parseNote(content); len(items) > 0 {
							if full := noteText(items); full != "" {
								text = full
							}
							if capture != nil {
								if noteBlocks[suffix] == nil {
									noteBlocks[suffix] = map[int64][]archive.NoteItem{}
								}
								noteBlocks[suffix][seq] = capture.noteItems(items, suffix, archive.SenderID(talker), ct/msgTimeDiv(ct))
							}
						}
					}
				}
				sender := owner
				if !fromMe {
					sender = ""
					if u, ok := n2[sid]; ok {
						sender = u
					} else if u := hash2user[suffix]; u != "" && !strings.HasSuffix(u, "@chatroom") {
						sender = u
					}
				}
				if capture != nil {
					packed, _ := hex.DecodeString(str(r["packed"]))
					if item := capture.resolve(lt, body, packed, suffix, hash2user[suffix], toInt(r["server_id"]), archive.SenderID(talker), ct/msgTimeDiv(ct)); item != nil {
						if messageAttachments[suffix] == nil {
							messageAttachments[suffix] = map[int64]*archive.Attachment{}
						}
						messageAttachments[suffix][seq] = item
					}
				}
				perConv[suffix] = append(perConv[suffix], model.Message{
					Seq:        seq,
					Timestamp:  time.Unix(ct/msgTimeDiv(ct), 0),
					FromMe:     fromMe,
					Sender:     sender,
					SenderName: displayName(contacts, sender),
					Type:       lt,
					SubType:    sub,
					Text:       text,
					Talker:     suffix,
				})
			}
		}
	}

	// Read the owner, conversation icons and distinct message participants.
	users := []string{owner}
	seen := map[string]bool{owner: true}
	var talkers, senders []string
	for suffix, msgs := range perConv {
		if user := hash2user[suffix]; user != "" {
			talkers = append(talkers, user)
		}
		for _, msg := range msgs {
			if msg.Sender != "" {
				senders = append(senders, msg.Sender)
			}
		}
	}
	sort.Strings(talkers)
	sort.Strings(senders)
	for _, user := range append(talkers, senders...) {
		if !seen[user] {
			users = append(users, user)
			seen[user] = true
		}
	}
	avatars := loadAvatars(dbDir, cdst, work, keys, users)
	if capture != nil {
		if err = capture.store.Finish(); err != nil {
			return nil, err
		}
	}
	sum := &Summary{Avatars: len(avatars), AvatarIndex: archive.AvatarIndex{
		OwnerID: archive.SenderID(owner), OwnerName: contacts[owner].nick, OwnerWeChatID: owner,
		Images: make(map[string][]byte, len(avatars)),
	}}
	if alias := contacts[owner].alias; alias != "" {
		sum.AvatarIndex.OwnerWeChatID = alias
	}
	for user, image := range avatars {
		sum.AvatarIndex.Images[archive.SenderID(user)] = image
	}
	if capture != nil {
		for _, item := range capture.store.Catalog() {
			if item.Kind != "preview" {
				sum.Attachments++
				sum.AttachmentBytes += item.Size
			}
		}
		sum.MissingAttachments = capture.missing
	}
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
		if avatar := avatars[talker]; len(avatar) > 0 {
			conv.Avatar = avatar
		}
		sort.Slice(msgs, func(i, j int) bool { return msgs[i].Seq < msgs[j].Seq })
		for _, m := range msgs {
			conv.Append(m, nil) // media lives in the conversation gallery, not per-message
			if capture != nil {
				conv.Messages[len(conv.Messages)-1].Attachment = messageAttachments[suffix][m.Seq]
				conv.Messages[len(conv.Messages)-1].Items = noteBlocks[suffix][m.Seq]
			}
			sum.Messages++
		}
		if msgDir != "" { // no msg/ directory: text only (chat-push)
			conv.Media = BackupConversationMedia(arc, msgDir, suffix, img, lep, sum, ffmpegBin)
		}
		if err := arc.SaveConversation(conv); err != nil {
			return nil, err
		}
		sum.Conversations++
	}
	return sum, nil
}

// BackupConversationMedia enumerates a conversation's downloaded attachments
// under msg/attach/<suffix> (the _h original in place of its compressed copy
// when both exist), decodes image .dat (JPEG/PNG stored directly; wxgf
// transcoded to a full-size JPEG via ffmpeg when available, else stored as-is
// with its thumbnail as a JPEG preview), stores them in the archive, and returns
// the manifest entries. ffmpegBin may be "" for ffmpeg on PATH. It needs no
// database, so it is also the standalone `media` command and independently
// testable.
func BackupConversationMedia(arc *archive.Archive, msgDir, suffix string, img ImageKey, backend lepan.Backend, sum *Summary, ffmpegBin string) []archive.MediaEntry {
	base := filepath.Join(msgDir, "attach", suffix)
	var out []archive.MediaEntry
	_ = filepath.WalkDir(base, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return nil
		}
		name := d.Name()
		if !strings.HasSuffix(name, ".dat") || strings.HasSuffix(name, "_t.dat") {
			return nil // skip non-.dat and thumbnails (thumbnails are used as previews)
		}
		// X.dat is WeChat's compressed copy; X_h.dat, when present, is the
		// full-resolution original of the same image, so keep only that.
		if !strings.HasSuffix(name, "_h.dat") {
			if _, err := os.Stat(strings.TrimSuffix(p, ".dat") + "_h.dat"); err == nil {
				return nil
			}
		}
		data, err := os.ReadFile(p)
		if err != nil {
			return nil
		}
		e := storeMediaFile(arc, data, p, img, backend, ffmpegBin)
		out = append(out, e)
		if sum != nil {
			sum.MediaStored++
			if e.Format == "wxgf" {
				sum.MediaWxgf++
			}
		}
		return nil
	})
	return out
}

// storeMediaFile decodes one media .dat and stores it (plus a preview for wxgf).
// When backend is a live node, it also uploads the stored file(s) and fills the
// CID/LePan URLs; otherwise the local copy stays pending.
func storeMediaFile(arc *archive.Archive, data []byte, path string, img ImageKey, backend lepan.Backend, ffmpegBin string) archive.MediaEntry {
	e := archive.MediaEntry{
		Kind:         string(model.KindImage),
		Month:        monthFromPath(path),
		OrigName:     strings.TrimSuffix(filepath.Base(path), ".dat"),
		BackupStatus: lepan.StatusPending,
	}
	out, ext := data, "bin"
	if IsDatV4(data) && len(img.AES) == 16 {
		if dec, dext, err := DecodeDatV4(data, img.AES, img.XOR); err == nil {
			out, ext = dec, dext
		}
	}
	if ext == "bin" && IsWxgf(out) {
		// Prefer a transcoded full-size JPEG. Keep the wxgf original as
		// provenance either way.
		if orig, err := arc.StoreMedia(out, "wxgf"); err == nil {
			e.OriginalAt, e.OriginalFmt = orig, "wxgf"
		}
		if jpg, _, cerr := WxgfToImage(out, ffmpegBin); cerr == nil {
			e.Format = "jpg"
			if rel, err := arc.StoreMedia(jpg, "jpg"); err == nil {
				e.ArchiveAt = rel
			}
			s := sha256.Sum256(jpg)
			e.SHA256 = hex.EncodeToString(s[:])
		} else {
			// No ffmpeg or undecodable: fall back to the wxgf original plus a
			// JPEG preview from the sibling _t thumbnail.
			e.Format = "wxgf"
			e.ArchiveAt = e.OriginalAt
			e.OriginalAt, e.OriginalFmt = "", ""
			th := strings.TrimSuffix(path, ".dat") + "_t.dat"
			if tb, err := os.ReadFile(th); err == nil && IsDatV4(tb) && len(img.AES) == 16 {
				if tdec, _, terr := DecodeDatV4(tb, img.AES, img.XOR); terr == nil {
					if prev, perr := arc.StoreMedia(tdec, "jpg"); perr == nil {
						e.Preview = prev
					}
				}
			}
			s := sha256.Sum256(out)
			e.SHA256 = hex.EncodeToString(s[:])
		}
	} else {
		e.Format = ext
		if rel, err := arc.StoreMedia(out, ext); err == nil {
			e.ArchiveAt = rel
		}
		s := sha256.Sum256(out)
		e.SHA256 = hex.EncodeToString(s[:])
	}

	// Upload to the node when a live backend is configured.
	if lepan.CheckConfig(backend) == nil {
		if e.ArchiveAt != "" {
			if cid, err := backend.Backup(arc.Abs(e.ArchiveAt), ""); err == nil && lepan.ValidCID(cid) {
				e.CID = cid
				e.LePanURL = lepan.IPFSShareURL(lepan.DefaultBase, cid, e.OrigName+"."+e.Format, backend.NodeID())
				e.BackupStatus = lepan.StatusBackedUp
			}
		}
		if e.Preview != "" {
			if pcid, err := backend.Backup(arc.Abs(e.Preview), ""); err == nil && lepan.ValidCID(pcid) {
				e.PreviewURL = lepan.IPFSShareURL(lepan.DefaultBase, pcid, e.OrigName+"_preview.jpg", backend.NodeID())
			}
		}
	}
	return e
}

func monthFromPath(p string) string {
	for _, seg := range strings.Split(p, string(filepath.Separator)) {
		if len(seg) == 7 && seg[4] == '-' && allDigits(seg[:4]) && allDigits(seg[5:]) {
			return seg
		}
	}
	return ""
}

func allDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return len(s) > 0
}

// msgTimeDiv returns 1000 when create_time is in milliseconds (13+ digits).
func msgTimeDiv(ct int64) int64 {
	if ct > 1e12 {
		return 1000
	}
	return 1
}

// --- contact / name2id / content helpers ---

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
		m[u] = contactInfo{alias: str(r["alias"]), nick: str(r["nick_name"]), remark: str(r["remark"])}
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
