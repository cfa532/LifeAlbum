// Package pipeline ties the stages together: discover the container, (for
// ingest) decrypt and read messages, resolve and preserve media, and write the
// archive incrementally.
package pipeline

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"wechat-ingester/internal/archive"
	"wechat-ingester/internal/db"
	"wechat-ingester/internal/key"
	"wechat-ingester/internal/media"
	"wechat-ingester/internal/model"
	"wechat-ingester/internal/source"
	"wechat-ingester/internal/state"
)

var sqliteMagic = []byte("SQLite format 3\x00")

// DBFileInfo describes one database file found under db_storage.
type DBFileInfo struct {
	Name      string
	Size      int64
	Encrypted bool
}

// ScanReport is the no-key inventory of what is available to ingest.
type ScanReport struct {
	Root       string
	Account    string
	Version    string
	DBFiles    []DBFileInfo
	MediaByDir map[string]int   // top-level msg/ subdir -> file count
	MediaBytes map[string]int64 // top-level msg/ subdir -> total bytes
	DatLegacy  int              // .dat decodable by single-XOR
	DatKeyed   int              // .dat needing the keyed path
	DatOther   int              // .dat unrecognized
}

// Scan inventories an account without needing the key. Useful immediately: it
// confirms the layout, WeChat version, which DBs are encrypted, and how much
// media is on disk right now (hence preservable).
func Scan(containerOverride, account string) (*ScanReport, error) {
	cont, err := source.Locate(containerOverride)
	if err != nil {
		return nil, err
	}
	acct, err := cont.Select(account)
	if err != nil {
		return nil, err
	}
	rep := &ScanReport{
		Root:       cont.Root,
		Account:    acct.WxID,
		Version:    acct.Version,
		MediaByDir: map[string]int{},
		MediaBytes: map[string]int64{},
	}

	// Databases and whether each is encrypted.
	_ = filepath.WalkDir(acct.DBDir, func(p string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(p, ".db") {
			return nil
		}
		fi, err := d.Info()
		if err != nil {
			return nil
		}
		rep.DBFiles = append(rep.DBFiles, DBFileInfo{
			Name:      mustRel(acct.DBDir, p),
			Size:      fi.Size(),
			Encrypted: !hasMagic(p, sqliteMagic),
		})
		return nil
	})
	sort.Slice(rep.DBFiles, func(i, j int) bool { return rep.DBFiles[i].Name < rep.DBFiles[j].Name })

	// Media inventory under msg/.
	_ = filepath.WalkDir(acct.MsgDir, func(p string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return nil
		}
		top := topDir(acct.MsgDir, p)
		fi, err := d.Info()
		if err != nil {
			return nil
		}
		rep.MediaByDir[top]++
		rep.MediaBytes[top] += fi.Size()
		if strings.HasSuffix(strings.ToLower(p), ".dat") {
			classifyDat(p, rep)
		}
		return nil
	})
	return rep, nil
}

// IngestReport summarizes a full run.
type IngestReport struct {
	Account        string
	NewMessages    int
	MediaStored    int
	MediaMissing   int
	Conversations  int
}

// Ingest runs the full incremental pipeline. The decryption/reading stage is
// delegated to package db; until a SQLCipher driver is wired it returns
// db.ErrDriverNotWired after completing all key-independent preparation, so the
// wiring point is obvious and the rest is already exercised.
func Ingest(containerOverride, account, archiveRoot, stateDir string, keys key.Provider, batch int) (*IngestReport, error) {
	cont, err := source.Locate(containerOverride)
	if err != nil {
		return nil, err
	}
	acct, err := cont.Select(account)
	if err != nil {
		return nil, err
	}

	arc, err := archive.Open(archiveRoot)
	if err != nil {
		return nil, err
	}
	hw, err := state.Load(filepath.Join(stateDir, acct.WxID+".highwater.json"), acct.WxID, acct.Version)
	if err != nil {
		return nil, err
	}

	k, err := keys.Key(acct.WxID)
	if err != nil {
		return nil, fmt.Errorf("ingest: acquiring key: %w", err)
	}

	workDir, err := os.MkdirTemp("", "wechat-ingest-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(workDir)

	store, err := db.OpenEncrypted(db.Options{DBDir: acct.DBDir, Key: k, WorkDir: workDir})
	if err != nil {
		return nil, err // currently db.ErrDriverNotWired — the wiring point
	}
	defer store.Close()

	return runIngest(acct, arc, hw, store, batch)
}

// runIngest contains the driver-independent ingest loop. It is separated so it
// can be unit-tested against a fake db.Store.
func runIngest(acct source.Account, arc *archive.Archive, hw *state.HighWater, store db.Store, batch int) (*IngestReport, error) {
	rep := &IngestReport{Account: acct.WxID}

	contacts, err := store.Contacts()
	if err != nil {
		return nil, err
	}
	names := make(map[string]model.Contact, len(contacts))
	for _, c := range contacts {
		names[c.UserName] = c
	}

	resolver := media.NewResolver(acct.MsgDir)
	convCache := map[string]*archive.Conversation{}

	for {
		msgs, advanced, err := store.MessagesSince(hwSnapshot(hw), batch)
		if err != nil {
			return nil, err
		}
		if len(msgs) == 0 {
			break
		}
		for _, m := range msgs {
			if c, ok := names[m.Talker]; ok {
				m.TalkerName = c.Display()
			}
			if c, ok := names[m.Sender]; ok {
				m.SenderName = c.Display()
			}
			entry := processMedia(arc, resolver, &m, rep)

			conv := convCache[m.Talker]
			if conv == nil {
				isRoom := strings.HasSuffix(m.Talker, "@chatroom")
				conv, err = arc.LoadConversation(m.Talker, m.TalkerName, isRoom)
				if err != nil {
					return nil, err
				}
				convCache[m.Talker] = conv
			}
			conv.Append(m, entry)
			rep.NewMessages++
		}
		for key, seq := range advanced {
			hw.Advance(key, seq)
		}
		// Flush after each batch so an interrupted long run is resumable.
		if err := flush(arc, convCache, hw); err != nil {
			return nil, err
		}
	}

	rep.Conversations = len(convCache)
	return rep, nil
}

// processMedia resolves a message's media, preserves it into the archive (with
// .dat images decoded), and returns the manifest entry.
func processMedia(arc *archive.Archive, resolver *media.Resolver, m *model.Message, rep *IngestReport) *archive.MediaEntry {
	if m.Media == nil {
		return nil
	}
	month := m.Timestamp.Format("2006-01")
	resolver.Resolve(m.Media, m.Talker, month)

	entry := &archive.MediaEntry{Kind: string(m.Media.Kind), OrigName: m.Media.Name}
	if m.Media.Missing || m.Media.RelPath == "" {
		entry.Missing = true
		rep.MediaMissing++
		return entry
	}

	srcAbs := resolver.Abs(m.Media.RelPath)
	data, err := os.ReadFile(srcAbs)
	if err != nil {
		entry.Missing = true
		rep.MediaMissing++
		return entry
	}

	ext := strings.TrimPrefix(strings.ToLower(filepath.Ext(m.Media.RelPath)), ".")
	if strings.HasSuffix(strings.ToLower(srcAbs), ".dat") && m.Media.Kind == model.KindImage {
		if decoded, dext, derr := media.DecodeDat(data); derr == nil {
			data, ext = decoded, dext
		}
		// On a keyed/unrecognized .dat we keep the raw bytes; the keyed decode
		// path fills this in once wired.
	}
	stored, err := arc.StoreMedia(data, ext)
	if err != nil {
		entry.Missing = true
		rep.MediaMissing++
		return entry
	}
	entry.ArchiveAt = stored
	rep.MediaStored++
	return entry
}

func flush(arc *archive.Archive, convCache map[string]*archive.Conversation, hw *state.HighWater) error {
	for _, c := range convCache {
		if err := arc.SaveConversation(c); err != nil {
			return err
		}
	}
	return hw.Save()
}

// --- small helpers ---

func hwSnapshot(hw *state.HighWater) map[string]int64 {
	// state.HighWater guards its own map; expose a plain copy for the query.
	out := map[string]int64{}
	for k := range hw.Seqs {
		out[k] = hw.Get(k)
	}
	return out
}

func mustRel(base, p string) string {
	if r, err := filepath.Rel(base, p); err == nil {
		return r
	}
	return p
}

func topDir(base, p string) string {
	rel, err := filepath.Rel(base, p)
	if err != nil {
		return ""
	}
	parts := strings.Split(rel, string(filepath.Separator))
	if len(parts) == 0 {
		return ""
	}
	return parts[0]
}

func hasMagic(path string, magic []byte) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	buf := make([]byte, len(magic))
	if _, err := f.Read(buf); err != nil {
		return false
	}
	return bytes.Equal(buf, magic)
}

func classifyDat(path string, rep *ScanReport) {
	f, err := os.Open(path)
	if err != nil {
		return
	}
	defer f.Close()
	buf := make([]byte, 8)
	n, _ := f.Read(buf)
	if n < 4 {
		rep.DatOther++
		return
	}
	switch {
	case buf[0] == 0x07 && (buf[1] == 0x08 || buf[1] == 0x09):
		rep.DatKeyed++
	default:
		rep.DatLegacy++
	}
}
