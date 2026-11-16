package main

// The household catalog is one private database MiMei per user holding one
// compact row per file or folder. File bytes stay immutable IPFS content; the
// catalog MiMei references each CID once per object with MMAddRef, so Leither
// itself keeps the pin count (verified on V0.24.27: two references of one CID
// read back as count 2).
//
// This service is the catalog's only writer. Directory, name and reference
// indexes are rebuilt from the rows when a catalog is first used and kept in
// memory; they are never stored a second time.
//
// Measured on minipc, V0.24.27, 2026-09-19:
//   - MMBackup of a database MiMei takes time proportional to the whole
//     database (0.14 s at 1,000 rows, 1.6 s at 10,000, 28 s at 100,000), and
//     only the newest backup is kept as a numbered version. Writes therefore
//     commit database transactions immediately and catalog_publish.go backs
//     the catalog up in batches, never once per request.
//   - The hprose bindings panic when Hget or Get meets a missing field, so the
//     catalog reads its database only with Hscan, which returns an empty page.
//   - A household session may not open "ipfs/<cid>" (1101 Permission denied);
//     bytes are read from Leither's loopback HTTP gateway (catalog_content.go).
import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	catalogStateVersion   = 2
	catalogChunkRows      = 1000 // rows per migration or reset transaction
	catalogScanPage       = 1000
	catalogReceiptSeconds = int64(14 * 24 * 60 * 60) // longer than any upload's idle window
)

type catalogPair struct {
	Field string
	Value any
}

type catalogObject struct {
	ID, Parent, Area, Name, Kind, CID string
	Size                              int64
	Revision                          uint64
	Created, Modified                 int64
	Trash                             bool
	// Set only on trash roots. An empty Parent marks a trash root whose
	// original folder no longer exists; it restores only to a chosen folder.
	OriginalPath string
}

type catalogReceipt struct {
	Expires     int64
	Fingerprint string
	Result      string // JSON; decoded afresh for every reply
}

type catalogDelivery struct {
	Path, Token, CID, Name string
	Size, Arrived          int64
	// The sender's own file name, and for a file that came as part of a folder the folder it sat in
	// (relative to the link's folder). Name carries a suffix that keeps held paths unique; it is never
	// what the owner sees or what the file is kept as. Deliveries held before these fields existed have
	// only Name.
	Dir      string `json:",omitempty"`
	Original string `json:",omitempty"`
}

// The whole catalog in memory, exactly as committed in the database.
type catalogIndex struct {
	revision, next, published uint64
	migrated                  bool
	objects                   map[string]*catalogObject
	children                  map[string]map[string]string // parent -> name -> id, live objects only
	counts                    map[string]int               // CID -> referencing objects and deliveries
	deliveries                map[string]catalogDelivery
	receipts                  map[string]catalogReceipt
	// The revision of each area's last visible change. List cursors check it
	// instead of the catalog revision, so an upload into backups no longer
	// restarts a Files listing. An area unchanged since loading reports the
	// revision the index was loaded at.
	areaRevision   map[string]uint64
	loadedRevision uint64
}

type userCatalog struct {
	owner   user // login identity and MiMei IDs only
	writeMu sync.Mutex
	indexMu sync.RWMutex
	index   *catalogIndex
	// Publication state, guarded by pubMu.
	pubMu                 sync.Mutex
	dirtySince, lastWrite time.Time
	notBefore             time.Time
	failures              int
	requested             bool
}

func catalogString(v any) string {
	if v == nil {
		return ""
	}
	if s, ok := v.(string); ok {
		return s
	}
	return fmt.Sprint(v)
}
func catalogRoot(area string) string { return "root:" + area }
func catalogJSON(v any) string       { b, _ := json.Marshal(v); return string(b) }

func compactCatalogID(id string) bool {
	if len(id) < 2 || len(id) > 14 || id[0] != 'n' {
		return false
	}
	n, err := strconv.ParseUint(id[1:], 36, 64)
	return err == nil && n > 0 && strconv.FormatUint(n, 36) == id[1:]
}

// One row per object: area/parent/name/kind/cid/size/revision/created/
// modified/trash/original. Numbers are base 36; kind is stored only when the
// file extension does not already imply it; modification time only when it
// differs from creation; empty trailing fields are dropped. Names never
// contain "/", and the original path is the final field.
func catalogEncodeObject(o catalogObject) string {
	area := "f"
	if o.Area == "backups" {
		area = "b"
	}
	kind := o.Kind
	if kind == "folder" {
		kind = "d"
	} else if kind == kindOf(o.Name, false, "") {
		kind = ""
	}
	modified := ""
	if o.Modified != o.Created {
		modified = strconv.FormatInt(o.Modified, 36)
	}
	trash := ""
	if o.Trash {
		trash = "t"
	}
	fields := []string{area, o.Parent, o.Name, kind, o.CID, strconv.FormatInt(o.Size, 36),
		strconv.FormatUint(o.Revision, 36), strconv.FormatInt(o.Created, 36), modified, trash, o.OriginalPath}
	return strings.TrimRight(strings.Join(fields, "/"), "/")
}

func catalogDecodeObject(id, raw string) (catalogObject, error) {
	fail := errors.New("invalid catalog object")
	f := strings.SplitN(raw, "/", 11)
	for len(f) < 11 {
		f = append(f, "")
	}
	o := catalogObject{ID: id, Parent: f[1], Name: f[2], CID: f[4], Trash: f[9] == "t", OriginalPath: f[10]}
	switch f[0] {
	case "f":
		o.Area = "files"
	case "b":
		o.Area = "backups"
	default:
		return o, fail
	}
	switch f[3] {
	case "d":
		o.Kind = "folder"
	case "":
		o.Kind = kindOf(o.Name, false, "")
	default:
		if !oneOf(f[3], "image", "video", "audio", "pdf", "file") {
			return o, fail
		}
		o.Kind = f[3]
	}
	var err error
	if o.Size, err = strconv.ParseInt(f[5], 36, 64); err != nil {
		return o, fail
	}
	if o.Revision, err = strconv.ParseUint(f[6], 36, 64); err != nil {
		return o, fail
	}
	if o.Created, err = strconv.ParseInt(f[7], 36, 64); err != nil {
		return o, fail
	}
	o.Modified = o.Created
	if f[8] != "" {
		if o.Modified, err = strconv.ParseInt(f[8], 36, 64); err != nil {
			return o, fail
		}
	}
	if !compactCatalogID(id) || o.Name == "" || cleanName(o.Name) != o.Name || (f[9] != "" && f[9] != "t") ||
		(o.Parent == "" && !o.Trash) || (o.Trash != (o.OriginalPath != "")) || (o.Kind == "folder") != (o.CID == "") {
		return o, fail
	}
	return o, nil
}

func catalogEncodeReceipt(r catalogReceipt) string {
	return strconv.FormatInt(r.Expires, 36) + "\n" + r.Fingerprint + "\n" + r.Result
}

func catalogDecodeReceipt(raw string) (catalogReceipt, error) {
	parts := strings.SplitN(raw, "\n", 3)
	if len(parts) != 3 {
		return catalogReceipt{}, errors.New("invalid catalog receipt")
	}
	expires, err := strconv.ParseInt(parts[0], 36, 64)
	if err != nil || !json.Valid([]byte(parts[2])) {
		return catalogReceipt{}, errors.New("invalid catalog receipt")
	}
	return catalogReceipt{Expires: expires, Fingerprint: parts[1], Result: parts[2]}, nil
}

func (r catalogReceipt) result() (map[string]any, error) {
	var result map[string]any
	if err := json.Unmarshal([]byte(r.Result), &result); err != nil {
		return nil, err
	}
	return result, nil
}

// A committed receipt answers a retried operation. A receipt past its expiry
// is treated as absent: the retry horizon is catalogReceiptSeconds.
func (ix *catalogIndex) receipt(id, fingerprint string) (map[string]any, error) {
	r, ok := ix.receipts[id]
	if !ok || r.Expires < now() {
		return nil, nil
	}
	if r.Fingerprint != fingerprint {
		return nil, errors.New("operation ID reused with different input")
	}
	return r.result()
}

// Reads over either the committed index or a transaction's pending view.
type catalogReader interface {
	object(id string) (catalogObject, error)
	child(parent, name string) string
	childIDs(parent string) []string // sorted by name
}

func (ix *catalogIndex) object(id string) (catalogObject, error) {
	if strings.HasPrefix(id, "root:") {
		return catalogObject{ID: id, Area: strings.TrimPrefix(id, "root:"), Kind: "folder"}, nil
	}
	o := ix.objects[id]
	if o == nil {
		return catalogObject{}, errors.New("lifedrive.file.not_found")
	}
	return *o, nil
}
func (ix *catalogIndex) child(parent, name string) string { return ix.children[parent][name] }
func (ix *catalogIndex) childIDs(parent string) []string {
	return sortedChildIDs(ix.children[parent])
}

func sortedChildIDs(names map[string]string) []string {
	keys := make([]string, 0, len(names))
	for name := range names {
		keys = append(keys, name)
	}
	sort.Strings(keys)
	ids := make([]string, 0, len(keys))
	for _, name := range keys {
		ids = append(ids, names[name])
	}
	return ids
}

func catalogResolve(r catalogReader, area, path string) (catalogObject, error) {
	if strings.HasPrefix(path, trashRoot+"/") {
		parts := strings.Split(strings.TrimPrefix(path, trashRoot+"/"), "/")
		o, err := r.object(parts[0])
		if err != nil || !o.Trash || o.Area != area {
			return catalogObject{}, errors.New("lifedrive.file.not_found")
		}
		for _, part := range parts[1:] {
			if o, err = r.object(r.child(o.ID, part)); err != nil {
				return catalogObject{}, errors.New("lifedrive.file.not_found")
			}
		}
		return o, nil
	}
	parts, err := splitCleanPath(path)
	if err != nil {
		return catalogObject{}, err
	}
	o, _ := r.object(catalogRoot(area))
	for _, part := range parts {
		if o, err = r.object(r.child(o.ID, part)); err != nil {
			return catalogObject{}, errors.New("lifedrive.file.not_found")
		}
	}
	return o, nil
}

func catalogPath(r catalogReader, o catalogObject) (string, error) {
	names := []string{}
	for !strings.HasPrefix(o.ID, "root:") {
		if len(names) > 256 {
			return "", errors.New("invalid catalog ancestry")
		}
		if o.Trash {
			prefix := trashRoot + "/" + o.ID
			for i := len(names) - 1; i >= 0; i-- {
				prefix += "/" + names[i]
			}
			return prefix, nil
		}
		names = append(names, o.Name)
		var err error
		if o, err = r.object(o.Parent); err != nil {
			return "", err
		}
	}
	path := ""
	for i := len(names) - 1; i >= 0; i-- {
		path += "/" + names[i]
	}
	if path == "" {
		path = "/"
	}
	return path, nil
}

func catalogView(r catalogReader, o catalogObject) (map[string]any, error) {
	path, err := catalogPath(r, o)
	if err != nil {
		return nil, err
	}
	shown := path
	if o.Trash {
		shown = o.OriginalPath
	}
	mime := mediaTypeOf(o.Name, o.Kind)
	if o.Kind == "folder" {
		mime = "inode/directory"
	}
	v := map[string]any{"object_id": shown, "logical_id": o.ID, "logical_parent_id": o.Parent, "revision": fmt.Sprint(o.Revision),
		"path": shown, "display_name": o.Name, "kind": o.Kind, "parent_id": parentID(shown), "parent_path": parentID(shown),
		"plaintext_size": o.Size, "content_id": o.CID, "media_type": mime,
		"created_at": time.Unix(o.Created, 0).UTC().Format(time.RFC3339), "modified_at": time.Unix(o.Modified, 0).UTC().Format(time.RFC3339),
		"storage_area": o.Area, "storage_state": "committed"}
	if o.Trash {
		v["trash_path"] = path
		v["original_path"] = shown
	}
	return v, nil
}

func (rt *runtime) userCatalog(u *user) *userCatalog {
	rt.catalogsMu.Lock()
	defer rt.catalogsMu.Unlock()
	if rt.catalogs == nil {
		rt.catalogs = map[string]*userCatalog{}
	}
	uc := rt.catalogs[u.ID]
	if uc == nil || uc.owner.CatalogMID != u.CatalogMID {
		uc = &userCatalog{owner: user{ID: u.ID, State: "active", AuthorityUID: u.AuthorityUID, CatalogMID: u.CatalogMID, DriveMID: u.DriveMID, RootMID: u.RootMID}}
		rt.catalogs[u.ID] = uc
	}
	return uc
}

// Caller holds writeMu. Returns a session and an open "cur" handle, loading
// the index first if needed. The caller closes the handle.
func (uc *userCatalog) open(rt *runtime) (string, string, error) {
	sid, h, err := uc.openHandle(rt)
	if err != nil {
		return "", "", err
	}
	if uc.current() == nil {
		ix, err := rt.loadCatalogIndex(uc, sid, h)
		if err != nil {
			_ = rt.rpc.MMClose(h)
			return "", "", err
		}
		uc.indexMu.Lock()
		uc.index = ix
		uc.indexMu.Unlock()
		if ix.revision > ix.published {
			uc.markDirty()
		}
	}
	return sid, h, nil
}

func (uc *userCatalog) openHandle(rt *runtime) (string, string, error) {
	var sid, h string
	var err error
	for attempt := 0; attempt < 2; attempt++ {
		sid, err = rt.login(&uc.owner)
		if err != nil {
			return "", "", err
		}
		h, err = rt.rpc.MMOpen(sid, uc.owner.CatalogMID, "cur")
		if err == nil {
			break
		}
		// Leither can reject a session before our reuse window ends. Retry
		// only this explicit pre-write authentication failure; replaying a
		// transaction after a timeout could repeat an already saved change.
		if err.Error() != "2:session id is not safe!" {
			return "", "", err
		}
		rt.forgetSession(&uc.owner, sid)
	}
	if err != nil {
		return "", "", err
	}
	return sid, h, nil
}

func (uc *userCatalog) current() *catalogIndex {
	uc.indexMu.RLock()
	defer uc.indexMu.RUnlock()
	return uc.index
}

// After an uncertain database outcome the in-memory copy may disagree with
// the database; drop it so the next use reloads the committed rows.
func (uc *userCatalog) invalidate() {
	uc.indexMu.Lock()
	uc.index = nil
	uc.indexMu.Unlock()
}

func catalogScan(rt *runtime, h, key string, fn func(field, value string) error) error {
	return catalogScanPrefix(rt, h, key, "", fn)
}

func catalogScanPrefix(rt *runtime, h, key, prefix string, fn func(field, value string) error) error {
	after, inclusive := prefix, prefix != ""
	for {
		page, err := rt.rpc.Hscan(h, key, after, "", catalogScanPage, inclusive)
		if err != nil {
			return err
		}
		for _, row := range page {
			if !strings.HasPrefix(row.Field, prefix) {
				return nil
			}
			if after != "" && (row.Field < after || row.Field == after && !inclusive) {
				return errors.New("catalog scan did not advance")
			}
			if err := fn(row.Field, catalogString(row.Value)); err != nil {
				return err
			}
			after, inclusive = row.Field, false
		}
		if len(page) < catalogScanPage {
			return nil
		}
	}
}

func catalogMeta(rt *runtime, h string) (map[string]string, error) {
	meta := map[string]string{}
	err := catalogScan(rt, h, "meta", func(field, value string) error {
		meta[field] = value
		return nil
	})
	return meta, err
}

func (rt *runtime) loadCatalogIndex(uc *userCatalog, sid, h string) (*catalogIndex, error) {
	ix := &catalogIndex{objects: map[string]*catalogObject{}, children: map[string]map[string]string{},
		counts: map[string]int{}, deliveries: map[string]catalogDelivery{}, receipts: map[string]catalogReceipt{},
		areaRevision: map[string]uint64{}}
	meta, err := catalogMeta(rt, h)
	if err != nil {
		return nil, err
	}
	if raw := meta["revision"]; raw != "" {
		if ix.revision, err = strconv.ParseUint(raw, 36, 64); err != nil {
			return nil, errors.New("invalid catalog revision")
		}
	}
	if raw := meta["next"]; raw != "" {
		if ix.next, err = strconv.ParseUint(raw, 36, 64); err != nil {
			return nil, errors.New("invalid catalog sequence")
		}
	}
	ix.migrated = meta["migrated"] == "1"
	err = catalogScan(rt, h, "objects", func(id, raw string) error {
		o, err := catalogDecodeObject(id, raw)
		if err != nil {
			return err
		}
		ix.add(&o)
		return nil
	})
	if err != nil {
		return nil, err
	}
	err = catalogScan(rt, h, "deliveries", func(path, raw string) error {
		d, err := decodeCatalogDelivery(path, raw)
		if err != nil {
			return err
		}
		ix.deliveries[path] = d
		ix.counts[d.CID]++
		return nil
	})
	if err != nil {
		return nil, err
	}
	err = catalogScan(rt, h, "ops", func(id, raw string) error {
		r, err := catalogDecodeReceipt(raw)
		if err != nil {
			return err
		}
		ix.receipts[id] = r
		return nil
	})
	if err != nil {
		return nil, err
	}
	for id, o := range ix.objects {
		if n, _ := strconv.ParseUint(id[1:], 36, 64); n > ix.next {
			return nil, errors.New("catalog object sequence is behind its objects")
		}
		if !o.Trash {
			if _, err := ix.object(o.Parent); err != nil {
				return nil, errors.New("catalog object has no parent")
			}
		}
	}
	// The newest backup is the only committed version; its revision tells
	// the publisher and upload retirement what other nodes can already see.
	versions, err := rt.containerVersions(sid, uc.owner.CatalogMID)
	if err != nil {
		return nil, err
	}
	if len(versions) > 0 {
		last, err := rt.rpc.MMOpen(sid, uc.owner.CatalogMID, "last")
		if err != nil {
			return nil, err
		}
		published, err := catalogMeta(rt, last)
		_ = rt.rpc.MMClose(last)
		if err != nil {
			return nil, err
		}
		if raw := published["revision"]; raw != "" {
			if ix.published, err = strconv.ParseUint(raw, 36, 64); err != nil {
				return nil, errors.New("invalid published catalog revision")
			}
		}
	}
	if err := rt.reconcileCatalogRefs(uc, sid, ix); err != nil {
		return nil, err
	}
	ix.loadedRevision = ix.revision
	return ix, nil
}

func decodeCatalogDelivery(path, raw string) (catalogDelivery, error) {
	var d catalogDelivery
	if json.Unmarshal([]byte(raw), &d) != nil || d.Path != path || !validSharedCID(d.CID) {
		return d, errors.New("invalid catalog delivery")
	}
	return d, nil
}

func (ix *catalogIndex) add(o *catalogObject) {
	ix.objects[o.ID] = o
	if !o.Trash {
		names := ix.children[o.Parent]
		if names == nil {
			names = map[string]string{}
			ix.children[o.Parent] = names
		}
		names[o.Name] = o.ID
	}
	if o.CID != "" {
		ix.counts[o.CID]++
	}
}

func (ix *catalogIndex) remove(o *catalogObject) {
	delete(ix.objects, o.ID)
	if !o.Trash && ix.children[o.Parent][o.Name] == o.ID {
		delete(ix.children[o.Parent], o.Name)
		if len(ix.children[o.Parent]) == 0 {
			delete(ix.children, o.Parent)
		}
	}
	if o.CID != "" {
		if ix.counts[o.CID]--; ix.counts[o.CID] <= 0 {
			delete(ix.counts, o.CID)
		}
	}
}

// Reference changes are journaled before Leither is asked to make them. After
// an interruption the catalog rows are authoritative: each journaled CID's
// Leither count is set to the number of rows that reference it.
type catalogRefJournal struct {
	CatalogMID string
	CIDs       []string
}

func (rt *runtime) refJournalPath(uid string) string {
	return filepath.Join(rt.cfg.StateDir, "catalog-refs", digest(uid)+".json")
}

func (rt *runtime) reconcileCatalogRefs(uc *userCatalog, sid string, ix *catalogIndex) error {
	path := rt.refJournalPath(uc.owner.ID)
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var journal catalogRefJournal
	if json.Unmarshal(raw, &journal) != nil {
		return errors.New("invalid catalog reference journal")
	}
	if journal.CatalogMID == uc.owner.CatalogMID {
		held, err := rt.rpc.MMGetRef(sid, uc.owner.CatalogMID, "cur")
		if err != nil {
			return err
		}
		for _, cid := range journal.CIDs {
			if err := rt.adjustCatalogRef(sid, uc.owner.CatalogMID, cid, ix.counts[cid]-held[cid]); err != nil {
				return err
			}
		}
	}
	return os.Remove(path)
}

func (rt *runtime) adjustCatalogRef(sid, mid, cid string, delta int) error {
	for ; delta > 0; delta-- {
		if _, err := rt.rpc.MMAddRef(sid, mid, cid); err != nil {
			return err
		}
	}
	for ; delta < 0; delta++ {
		if _, err := rt.rpc.MMDelRef(sid, mid, cid); err != nil {
			return err
		}
	}
	return nil
}

// Read-only access to the committed index. The callback must not block on
// I/O: writers wait for readers before publishing their changes in memory.
func (rt *runtime) readCatalog(u *user, fn func(ix *catalogIndex) error) error {
	uc := rt.userCatalog(u)
	for attempt := 0; attempt < 2; attempt++ {
		uc.indexMu.RLock()
		if ix := uc.index; ix != nil {
			err := fn(ix)
			uc.indexMu.RUnlock()
			return err
		}
		uc.indexMu.RUnlock()
		uc.writeMu.Lock()
		_, h, err := uc.open(rt)
		if err == nil {
			_ = rt.rpc.MMClose(h)
		}
		uc.writeMu.Unlock()
		if err != nil {
			return err
		}
	}
	return errors.New("catalog unavailable; retry")
}

// Cursors include the listed area's revision. A change in that area requires
// restarting the read; pages from different revisions are never combined.
// Changes in another area, or receipts alone, leave the listing valid.
type catalogFrame struct{ ID, After string }
type catalogCursor struct {
	Revision uint64
	Scope    string
	Queue    []catalogFrame
	After    string
}

func cursorEncode(v catalogCursor) string {
	return base64.RawURLEncoding.EncodeToString([]byte(catalogJSON(v)))
}

func (ix *catalogIndex) areaRev(area string) uint64 {
	if rev, ok := ix.areaRevision[area]; ok {
		return rev
	}
	return ix.loadedRevision
}

func (ix *catalogIndex) cursor(raw, scope, area string, queue []string) (catalogCursor, error) {
	frames := []catalogFrame{}
	for _, id := range queue {
		frames = append(frames, catalogFrame{ID: id})
	}
	revision := ix.areaRev(area)
	v := catalogCursor{Revision: revision, Scope: scope, Queue: frames}
	if raw != "" {
		b, err := base64.RawURLEncoding.DecodeString(raw)
		if err != nil || len(b) > 65536 || json.Unmarshal(b, &v) != nil || v.Scope != scope || v.Revision != revision {
			return v, errors.New("catalog_cursor_changed: restart listing")
		}
	}
	return v, nil
}
