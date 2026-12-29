package main

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeLeither models the database MiMei behaviour measured on V0.24.27:
// transactions per handle, Hscan paging after a field, one retained backup
// ("last"), per-MiMei reference counts, and content readable by CID only over
// the HTTP gateway.
type fakeLeither struct {
	mu                        sync.Mutex
	dbs                       map[string]*fakeDB
	handles                   map[string]fakeHandle
	content                   map[string][]byte
	trees                     map[string][]lsLink // FilesLs URL -> entries (legacy drives)
	failLs                    map[string]bool
	failCommit, applyThenFail bool
	failAddRef                bool
	nextHandle                int
	backups                   int
}

type fakeDB struct {
	cur, last map[string]map[string]string
	version   string
	refs      map[string]int
}

type fakeHandle struct {
	mid     string
	version string
	pending map[string]map[string]*string // key -> field -> value (nil deletes)
	inTx    bool
}

func copyRows(src map[string]map[string]string) map[string]map[string]string {
	out := map[string]map[string]string{}
	for k, fields := range src {
		out[k] = map[string]string{}
		for f, v := range fields {
			out[k][f] = v
		}
	}
	return out
}

func fakeCID(data []byte) string {
	const alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
	sum := sha256.Sum256(data)
	b := []byte("Qm")
	for i := 0; len(b) < 46; i++ {
		b = append(b, alphabet[int(sum[i%32])%len(alphabet)])
	}
	return string(b)
}

func newFakeRuntime(t *testing.T) (*runtime, *fakeLeither, *user) {
	t.Helper()
	f := &fakeLeither{dbs: map[string]*fakeDB{}, handles: map[string]fakeHandle{}, content: map[string][]byte{}, trees: map[string][]lsLink{}, failLs: map[string]bool{}}
	gateway := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		data, ok := f.content[strings.TrimPrefix(r.URL.Path, "/ipfs/")]
		f.mu.Unlock()
		if !ok {
			w.WriteHeader(404)
			return
		}
		var start, end int64
		if _, err := fmt.Sscanf(r.Header.Get("Range"), "bytes=%d-%d", &start, &end); err != nil || start >= int64(len(data)) {
			w.WriteHeader(416)
			return
		}
		end = min(end, int64(len(data))-1)
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, len(data)))
		w.WriteHeader(206)
		_, _ = w.Write(data[start : end+1])
	}))
	t.Cleanup(gateway.Close)
	rt := &runtime{cfg: config{StateDir: t.TempDir(), Upstream: gateway.URL, AppID: "appabcdefgh", PrivateRight: 7}, sessions: map[string]session{}}
	u := &user{ID: "userabcdefgh", State: "active", DriveMID: "driveabcdefgh", Devices: map[string]*device{}}
	rt.sessions[u.ID] = session{sid: "sid", expires: time.Now().Add(time.Hour)}
	r := &rt.rpc
	r.MMCreate = func(_, _, _, mark string, _ byte, _ uint64) (string, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		mid := "mid" + strings.NewReplacer(":", "-").Replace(mark)
		if f.dbs[mid] == nil {
			f.dbs[mid] = &fakeDB{cur: map[string]map[string]string{}, refs: map[string]int{}}
		}
		return mid, nil
	}
	r.MMGetRight = func(string, string, string) (uint64, error) { return 7, nil }
	r.MMOpen = func(_, mid, version string) (string, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		db := f.dbs[mid]
		if db == nil || (version == "last" && db.last == nil) {
			return "", errors.New("not exist")
		}
		f.nextHandle++
		h := fmt.Sprint("h", f.nextHandle)
		f.handles[h] = fakeHandle{mid: mid, version: version}
		return h, nil
	}
	r.MMClose = func(h string) error {
		f.mu.Lock()
		defer f.mu.Unlock()
		delete(f.handles, h)
		return nil
	}
	rows := func(h string) map[string]map[string]string {
		fh := f.handles[h]
		db := f.dbs[fh.mid]
		if fh.version == "last" {
			return db.last
		}
		return db.cur
	}
	r.Begin = func(h string, _ int) error {
		f.mu.Lock()
		defer f.mu.Unlock()
		fh := f.handles[h]
		fh.inTx, fh.pending = true, map[string]map[string]*string{}
		f.handles[h] = fh
		return nil
	}
	write := func(h, key, field string, value *string) {
		fh := f.handles[h]
		if fh.inTx {
			if fh.pending[key] == nil {
				fh.pending[key] = map[string]*string{}
			}
			fh.pending[key][field] = value
			return
		}
		apply(rows(h), key, field, value)
	}
	r.Hset = func(h, key, field string, value any) (int64, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		v := fmt.Sprint(value)
		write(h, key, field, &v)
		return 1, nil
	}
	r.Hdel = func(h, key string, fields ...string) (int64, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		for _, field := range fields {
			write(h, key, field, nil)
		}
		return int64(len(fields)), nil
	}
	r.Commit = func(h string) error {
		f.mu.Lock()
		defer f.mu.Unlock()
		fh := f.handles[h]
		if f.failCommit {
			fh.inTx = false
			f.handles[h] = fh
			return errors.New("commit failed")
		}
		for key, fields := range fh.pending {
			for field, value := range fields {
				apply(rows(h), key, field, value)
			}
		}
		fh.inTx, fh.pending = false, nil
		f.handles[h] = fh
		if f.applyThenFail {
			return errors.New("reply lost")
		}
		return nil
	}
	r.Rollback = func(h string) error {
		f.mu.Lock()
		defer f.mu.Unlock()
		fh := f.handles[h]
		fh.inTx, fh.pending = false, nil
		f.handles[h] = fh
		return nil
	}
	r.Hscan = func(h, key, after, _ string, limit int, _ bool) ([]catalogPair, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		fields := []string{}
		for field := range rows(h)[key] {
			if field > after {
				fields = append(fields, field)
			}
		}
		sort.Strings(fields)
		if len(fields) > limit {
			fields = fields[:limit]
		}
		out := []catalogPair{}
		for _, field := range fields {
			out = append(out, catalogPair{Field: field, Value: rows(h)[key][field]})
		}
		return out, nil
	}
	r.MMBackup = func(_, mid, _ string, _ ...string) (string, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		db := f.dbs[mid]
		if db == nil {
			return "", errors.New("not exist")
		}
		f.backups++
		db.last = copyRows(db.cur)
		db.version = fmt.Sprint(f.backups * 6)
		return db.version, nil
	}
	rt.backupCatalog = r.MMBackup
	r.GetVar = func(_, name string, args ...string) (any, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		db := f.dbs[args[0]]
		if db == nil || db.version == "" {
			return nil, nil
		}
		return []any{db.version, "last"}, nil
	}
	r.MMAddRef = func(_, mid string, ids ...string) (int, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		if f.failAddRef {
			return 0, errors.New("add ref failed")
		}
		for _, id := range ids {
			f.dbs[mid].refs[id]++
		}
		return len(ids), nil
	}
	r.MMDelRef = func(_, mid string, ids ...string) (int, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		for _, id := range ids {
			if f.dbs[mid].refs[id]--; f.dbs[mid].refs[id] <= 0 {
				delete(f.dbs[mid].refs, id)
			}
		}
		return len(ids), nil
	}
	r.MMGetRef = func(_, mid, _ string) (map[string]int, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		out := map[string]int{}
		for id, n := range f.dbs[mid].refs {
			out[id] = n
		}
		return out, nil
	}
	r.FilesLs = func(_, url string) ([]lsLink, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		if f.failLs[url] {
			return nil, errors.New("listing failed")
		}
		return f.trees[url], nil
	}
	r.FilesStat = func(_, p string) (any, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		cid := strings.TrimPrefix(p, "ipfs/")
		data, ok := f.content[cid]
		if !ok {
			return nil, errors.New("not exist")
		}
		return map[string]any{"Hash": cid, "Size": uint64(len(data))}, nil
	}
	r.IpfsAdd = func(_, path string) (string, error) {
		data, err := os.ReadFile(path)
		if err != nil {
			return "", err
		}
		f.mu.Lock()
		defer f.mu.Unlock()
		cid := fakeCID(data)
		f.content[cid] = data
		return cid, nil
	}
	return rt, f, u
}

func apply(rows map[string]map[string]string, key, field string, value *string) {
	if value == nil {
		delete(rows[key], field)
		return
	}
	if rows[key] == nil {
		rows[key] = map[string]string{}
	}
	rows[key][field] = *value
}

// newCatalog creates an empty, migrated catalog for u.
func newCatalog(t *testing.T, rt *runtime, u *user) {
	t.Helper()
	mid, err := rt.migrateCatalog(u, nil)
	if err != nil {
		t.Fatal(err)
	}
	u.CatalogMID = mid
}

func (f *fakeLeither) addContent(data string) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	cid := fakeCID([]byte(data))
	f.content[cid] = []byte(data)
	return cid
}

func (f *fakeLeither) refs(mid string) map[string]int {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := map[string]int{}
	for id, n := range f.dbs[mid].refs {
		out[id] = n
	}
	return out
}

func (f *fakeLeither) rowCount(mid, key string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.dbs[mid].cur[key])
}

func attachFile(t *testing.T, rt *runtime, u *user, area, path, cid string, size int64, op string) map[string]any {
	t.Helper()
	result, err := rt.writeCatalog(u, op, "", func(tx *catalogTx) (map[string]any, error) {
		o, err := tx.attach(area, path, "", cid, kindOf(path, false, ""), size, "")
		if err != nil {
			return nil, err
		}
		view, err := catalogView(tx, o)
		return map[string]any{"object": view}, err
	})
	if err != nil {
		t.Fatal(err)
	}
	return result
}

func files(u *user, area string) *user {
	owner := *u
	owner.CatalogArea = area
	return &owner
}

func listAll(t *testing.T, rt *runtime, u *user, area, path string) []string {
	t.Helper()
	cursor, paths := "", []string{}
	for {
		result, err := rt.catalogEntry(files(u, area), "drive_list", map[string]string{"path": path, "cursor": cursor, "limit": "2"})
		if err != nil {
			t.Fatal(err)
		}
		for _, o := range result["objects"].([]map[string]any) {
			paths = append(paths, str(o, "path"))
		}
		if cursor = str(result, "next_cursor"); cursor == "" {
			return paths
		}
	}
}

func TestCatalogObjectEncoding(t *testing.T) {
	for _, o := range []catalogObject{
		{ID: "n1", Parent: "root:backups", Area: "backups", Name: "IMG_20260919_120000.jpg", Kind: "image", CID: fakeCID([]byte("a")), Size: 4000000, Revision: 12, Created: 1726740000, Modified: 1726740000},
		{ID: "n2", Parent: "n1", Area: "files", Name: "Holiday", Kind: "folder", Revision: 3, Created: 1726740000, Modified: 1726749999},
		{ID: "n3", Parent: "", Area: "files", Name: "notes.bin", Kind: "pdf", CID: fakeCID([]byte("b")), Size: 0, Revision: 9, Created: 5, Modified: 6, Trash: true, OriginalPath: "/Old/sub/notes.bin"},
	} {
		raw := catalogEncodeObject(o)
		back, err := catalogDecodeObject(o.ID, raw)
		if err != nil || back != o {
			t.Fatalf("round trip %q: %+v %v", raw, back, err)
		}
	}
	for _, raw := range []string{"x/root:files/a.txt//", "f//a.txt//Qm/1/1/1", "f/root:files/a/b.txt///1/1/1", "f/root:files/a.txt/d/cid/1/1/1"} {
		if _, err := catalogDecodeObject("n1", raw); err == nil {
			t.Fatalf("accepted %q", raw)
		}
	}
}

// Rows written per file, and their size, for the documentation.
func TestCatalogEntrySize(t *testing.T) {
	cid := "QmVU3Hx9mdYzFw6TrvsMbBh2mVAAhLsRxb8dvNA5Q6gMEG"
	for _, name := range []string{"IMG_20260919_120000.jpg", "note_0000.txt", "IMG_4821--3f9a1c2b7d4e-8c1f5a0b2e9d7c3a.HEIC"} {
		o := catalogObject{ID: "n7ps", Parent: "n2", Area: "backups", Name: name, Kind: kindOf(name, false, ""), CID: cid, Size: 3500000, Revision: 9876, Created: time.Date(2026, 9, 19, 12, 0, 0, 0, time.UTC).Unix()}
		o.Modified = o.Created
		raw := catalogEncodeObject(o)
		t.Logf("%-48s row=%d bytes (field %d + value %d)", name, len(o.ID)+len(raw), len(o.ID), len(raw))
		if len(o.ID)+len(raw) > 180 {
			t.Fatalf("row larger than expected: %d", len(raw))
		}
	}
}

func TestCatalogUploadReceiptsAndReferences(t *testing.T) {
	rt, f, u := newFakeRuntime(t)
	newCatalog(t, rt, u)
	cid := f.addContent("photo")
	first := attachFile(t, rt, u, "backups", "/Phone/2026/09/a.jpg", cid, 5, "upload:one")
	again := attachFile(t, rt, u, "backups", "/Phone/2026/09/a.jpg", cid, 5, "upload:one")
	if catalogJSON(first) != catalogJSON(again) {
		t.Fatal("a retried operation must return its first result")
	}
	if f.refs(u.CatalogMID)[cid] != 1 {
		t.Fatalf("one object references its content once: %v", f.refs(u.CatalogMID))
	}
	// One permanent row per object: four folders plus the file.
	if n := f.rowCount(u.CatalogMID, "objects"); n != 4 {
		t.Fatalf("objects=%d", n)
	}
	attachFile(t, rt, u, "files", "/copy.jpg", cid, 5, "pin")
	if f.refs(u.CatalogMID)[cid] != 2 {
		t.Fatalf("two objects, two references: %v", f.refs(u.CatalogMID))
	}
	if _, err := rt.writeCatalog(u, "upload:one", "other", func(*catalogTx) (map[string]any, error) { return nil, nil }); err == nil {
		t.Fatal("reused operation ID with different input accepted")
	}
	// Trash and purge the Files copy: its reference goes, the backup's stays.
	fu := files(u, "files")
	if _, err := rt.catalogEntry(fu, "object_trash", map[string]string{"path": "/copy.jpg", "operation_id": "t1"}); err != nil {
		t.Fatal(err)
	}
	trashed, err := rt.catalogEntry(fu, "trash_list", map[string]string{})
	if err != nil {
		t.Fatal(err)
	}
	rows := trashed["objects"].([]map[string]any)
	if len(rows) != 1 || f.refs(u.CatalogMID)[cid] != 2 {
		t.Fatalf("trash keeps content referenced: %v %v", rows, f.refs(u.CatalogMID))
	}
	if _, err := rt.catalogEntry(fu, "object_purge", map[string]string{"trash_path": str(rows[0], "trash_path"), "operation_id": "p1"}); err != nil {
		t.Fatal(err)
	}
	if f.refs(u.CatalogMID)[cid] != 1 {
		t.Fatalf("purge releases exactly one reference: %v", f.refs(u.CatalogMID))
	}
}

func TestCatalogMoveTrashRestoreSearchAndPaging(t *testing.T) {
	rt, f, u := newFakeRuntime(t)
	newCatalog(t, rt, u)
	fu := files(u, "files")
	for i, p := range []string{"/A/one.txt", "/A/B/two.txt", "/A/B/three.txt", "/C/four.txt"} {
		attachFile(t, rt, u, "files", p, f.addContent(p), int64(i+1), "up"+fmt.Sprint(i))
	}
	before := f.rowCount(u.CatalogMID, "objects")
	if _, err := rt.catalogEntry(fu, "object_move", map[string]string{"source_path": "/A", "destination_parent": "/C", "name": "Moved", "operation_id": "m1"}); err != nil {
		t.Fatal(err)
	}
	got := listAll(t, rt, u, "files", "/")
	want := []string{"/C", "/C/Moved", "/C/Moved/B", "/C/Moved/B/three.txt", "/C/Moved/B/two.txt", "/C/Moved/one.txt", "/C/four.txt"}
	if strings.Join(got, ",") != strings.Join(want, ",") {
		t.Fatalf("listing after move:\n got %v\nwant %v", got, want)
	}
	if f.rowCount(u.CatalogMID, "objects") != before {
		t.Fatal("a move adds no rows")
	}
	if _, err := rt.catalogEntry(fu, "object_move", map[string]string{"source_path": "/C", "destination_parent": "/C/Moved/B", "operation_id": "m2"}); err == nil {
		t.Fatal("moved a folder into itself")
	}
	search := func(q string) int {
		result, err := rt.catalogEntry(fu, "drive_search", map[string]string{"query": q})
		if err != nil {
			t.Fatal(err)
		}
		return len(result["objects"].([]map[string]any))
	}
	if search("TWO") != 1 || search("o") != 4 { // one, two, four and the Moved folder
		t.Fatalf("search: two=%d o=%d", search("TWO"), search("o"))
	}
	if _, err := rt.catalogEntry(fu, "object_trash", map[string]string{"path": "/C/Moved/B", "operation_id": "t1"}); err != nil {
		t.Fatal(err)
	}
	if search("two") != 0 {
		t.Fatal("search returned a file inside a trashed folder")
	}
	trash, _ := rt.catalogEntry(fu, "trash_list", map[string]string{})
	item := trash["objects"].([]map[string]any)[0]
	if str(item, "original_path") != "/C/Moved/B" {
		t.Fatalf("trash item: %v", item)
	}
	if _, err := rt.catalogEntry(fu, "trash_restore", map[string]string{"trash_path": str(item, "trash_path"), "operation_id": "r1"}); err != nil {
		t.Fatal(err)
	}
	if search("two") != 1 {
		t.Fatal("restore did not bring the folder back")
	}
	// A listing whose catalog changed between pages restarts.
	first, err := rt.catalogEntry(fu, "drive_list", map[string]string{"path": "/", "limit": "2"})
	if err != nil {
		t.Fatal(err)
	}
	attachFile(t, rt, u, "files", "/new.txt", f.addContent("new"), 3, "up9")
	if _, err := rt.catalogEntry(fu, "drive_list", map[string]string{"path": "/", "limit": "2", "cursor": str(first, "next_cursor")}); err == nil || !strings.Contains(err.Error(), "catalog_cursor_changed") {
		t.Fatalf("stale cursor accepted: %v", err)
	}
}

func TestCatalogFileReadThroughGateway(t *testing.T) {
	rt, f, u := newFakeRuntime(t)
	newCatalog(t, rt, u)
	data := strings.Repeat("0123456789", 100000)
	attachFile(t, rt, u, "files", "/big.bin", f.addContent(data), int64(len(data)), "up")
	fu := files(u, "files")
	read, err := rt.catalogEntry(fu, "file_read", map[string]string{"path": "/big.bin", "start": "999990", "count": "524288"})
	if err != nil {
		t.Fatal(err)
	}
	if string(read["bytes"].([]byte)) != data[999990:] || read["eof"] != true {
		t.Fatalf("tail read: %d bytes eof=%v", len(read["bytes"].([]byte)), read["eof"])
	}
	if _, err := rt.catalogEntry(fu, "file_read", map[string]string{"path": "/big.bin", "content_id": "QmOther"}); err == nil {
		t.Fatal("read under a changed content ID")
	}
}

// Interrupted reference changes are reconciled to the committed rows.
func TestCatalogReferenceReconciliation(t *testing.T) {
	for _, scenario := range []string{"commit fails", "reply lost"} {
		t.Run(scenario, func(t *testing.T) {
			rt, f, u := newFakeRuntime(t)
			newCatalog(t, rt, u)
			cid := f.addContent("x")
			if scenario == "commit fails" {
				f.failCommit = true
			} else {
				f.applyThenFail = true
			}
			if _, err := rt.writeCatalog(u, "op", "", func(tx *catalogTx) (map[string]any, error) {
				_, err := tx.attach("files", "/x", "", cid, "file", 1, "")
				return nil, err
			}); err == nil {
				t.Fatal("expected a commit error")
			}
			f.failCommit, f.applyThenFail = false, false
			// The next use reloads the committed rows and reconciles.
			var objects int
			if err := rt.readCatalog(u, func(ix *catalogIndex) error { objects = len(ix.objects); return nil }); err != nil {
				t.Fatal(err)
			}
			want := map[string]int{"commit fails": 0, "reply lost": 1}[scenario]
			if objects != want || f.refs(u.CatalogMID)[cid] != want {
				t.Fatalf("objects=%d refs=%v, want %d", objects, f.refs(u.CatalogMID), want)
			}
			if _, err := os.Stat(rt.refJournalPath(u.ID)); !os.IsNotExist(err) {
				t.Fatal("journal not cleared")
			}
		})
	}
}

func TestCatalogPublishBatches(t *testing.T) {
	rt, f, u := newFakeRuntime(t)
	newCatalog(t, rt, u)
	backups := f.backups
	for i := 0; i < 20; i++ {
		attachFile(t, rt, u, "files", fmt.Sprintf("/f%d", i), f.addContent(fmt.Sprint(i)), 1, fmt.Sprint("op", i))
	}
	if f.backups != backups {
		t.Fatal("writes backed the catalog up individually")
	}
	uc := rt.userCatalog(u)
	uc.pubMu.Lock()
	uc.lastWrite = time.Now().Add(-publishQuietDelay)
	uc.pubMu.Unlock()
	if next := rt.publishDueCatalogs(); !next.IsZero() {
		t.Fatalf("nothing should remain due: %v", next)
	}
	if f.backups != backups+1 {
		t.Fatalf("expected one batched backup, got %d", f.backups-backups)
	}
	published := uint64(0)
	_ = rt.readCatalog(u, func(ix *catalogIndex) error { published = ix.published; return nil })
	if published != uc.current().revision {
		t.Fatalf("published=%d revision=%d", published, uc.current().revision)
	}
}

func TestCatalogMigrationResumesAndKeepsTrash(t *testing.T) {
	rt, f, u := newFakeRuntime(t)
	backup := "backupabcdefgh"
	cid := func(s string) string { return f.addContent(s) }
	photo, other := cid("photo"), cid("other")
	f.trees[mimeiURL(u.DriveMID, "last", "/")] = []lsLink{
		{Name: "Docs", Hash: "dirdocs", Type: 1},
		{Name: ".lifedrive-trash", Hash: "dirtrash", Type: 1},
	}
	f.trees["ipfs/dirdocs"] = []lsLink{{Name: "a.txt", Hash: cid("a"), Size: 1, Type: 2}}
	f.trees["ipfs/dirtrash"] = []lsLink{
		{Name: percentEncode("/Docs/old.txt"), Hash: cid("old"), Size: 3, Type: 2},
		{Name: percentEncode("/Gone/lost"), Hash: "dirlost", Type: 1},
	}
	f.trees["ipfs/dirlost"] = []lsLink{{Name: "in.txt", Hash: cid("in"), Size: 2, Type: 2}}
	f.trees[mimeiURL(backup, "last", "/")] = []lsLink{{Name: "Phone", Hash: "dirphone", Type: 1}}
	f.trees["ipfs/dirphone"] = []lsLink{{Name: "p.jpg", Hash: photo, Size: 5, Type: 2}, {Name: "q.jpg", Hash: other, Size: 5, Type: 2}}
	// First attempt fails part-way, after the Files tree committed.
	f.failLs["ipfs/dirphone"] = true
	if _, err := rt.migrateCatalog(u, []string{backup}); err == nil {
		t.Fatal("expected interrupted migration")
	}
	f.failLs["ipfs/dirphone"] = false
	mid, err := rt.migrateCatalog(u, []string{backup})
	if err != nil {
		t.Fatal(err)
	}
	u.CatalogMID = mid
	if got := strings.Join(listAll(t, rt, u, "files", "/"), ","); got != "/Docs,/Docs/a.txt" {
		t.Fatalf("files: %s", got)
	}
	if got := strings.Join(listAll(t, rt, u, "backups", "/"), ","); got != "/Phone,/Phone/p.jpg,/Phone/q.jpg" {
		t.Fatalf("backups: %s", got)
	}
	trash, _ := rt.catalogEntry(files(u, "files"), "trash_list", map[string]string{})
	rows := trash["objects"].([]map[string]any)
	if len(rows) != 2 {
		t.Fatalf("trash: %v", rows)
	}
	detached := 0
	for _, row := range rows {
		if str(row, "logical_parent_id") == "" {
			detached++
			if str(row, "original_path") != "/Gone/lost" {
				t.Fatal("wrong detached trash item")
			}
		}
	}
	if detached != 1 {
		t.Fatal("a trashed item whose folder is gone must not recreate it")
	}
	if _, err := rt.catalogEntry(files(u, "files"), "drive_list", map[string]string{"path": "/Gone"}); err == nil {
		t.Fatal("migration recreated a deleted folder")
	}
	var objects int
	_ = rt.readCatalog(u, func(ix *catalogIndex) error { objects = len(ix.objects); return nil })
	if objects != 8 { // Docs, a.txt, old.txt, lost, lost/in.txt, Phone, p.jpg, q.jpg
		t.Fatalf("objects=%d", objects)
	}
	for c, n := range f.refs(mid) {
		if n != 1 {
			t.Fatalf("content %s referenced %d times after a resumed migration", c, n)
		}
	}
	if f.dbs[mid].last == nil || f.dbs[mid].last["meta"]["migrated"] != "1" {
		t.Fatal("migration must end with one backup of the complete catalog")
	}
}

// The request path end to end: the first content request starts migration,
// an upload commits in its own request, one batched backup follows, and the
// staged file is retired only after that backup is verified.
func TestServiceUploadCommitsThenRetiresAfterBackup(t *testing.T) {
	rt, f, u := newFakeRuntime(t)
	u.BackupMID = "backupsabcdefgh" // provisioned at service start
	u.Devices["dev"] = &device{ID: "dev", State: "active"}
	s := &service{cfg: rt.cfg, runtime: rt, uploads: map[string]upload{}, tickets: map[string]ticket{}, commitWake: make(chan struct{}, 1),
		state: &state{Version: 1, Users: map[string]*user{u.ID: u}, Invitations: map[string]*invitation{}, Nonces: map[string]int64{}}}
	d := u.Devices["dev"]
	call := func(op string, values map[string]string, chunk []byte) (map[string]any, error) {
		s.mu.Lock()
		defer s.mu.Unlock()
		values["storage_area"] = "backups"
		result, err := s.entry(u, d, request{Op: op, Values: values, Nonce: randomID() + randomID(), Chunk: chunk})
		if err != nil {
			return nil, err
		}
		return result.(map[string]any), nil
	}
	if _, err := call("drive_list", map[string]string{}, nil); err != errCatalogMigrating {
		t.Fatalf("first request should start migration: %v", err)
	}
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		s.mu.Lock()
		done := u.CatalogMID != ""
		s.mu.Unlock()
		if done {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("migration did not finish")
		}
	}
	if s.state.Version != catalogStateVersion {
		t.Fatal("state version must be raised before the catalog format is written")
	}
	payload := []byte("backup bytes")
	begun, err := call("upload_begin", map[string]string{"parent_path": "/Phone/2026/09", "name": "a.jpg", "size": fmt.Sprint(len(payload)), "upload_token": "tok"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	id := str(begun, "upload_id")
	done, err := call("upload_write", map[string]string{"upload_id": id, "offset": "0", "finish_upload": "1"}, payload)
	if err != nil {
		t.Fatal(err)
	}
	if str(done, "storage_state") != "committed" {
		t.Fatalf("upload should commit in its request: %v", done)
	}
	listed, err := call("drive_list", map[string]string{}, nil)
	if err != nil || len(listed["objects"].([]map[string]any)) != 4 {
		t.Fatalf("listing: %v %v", listed, err)
	}
	s.mu.Lock()
	a := s.uploads[id]
	s.mu.Unlock()
	if !a.Complete {
		t.Fatal("committed upload stays journaled until backed up")
	}
	if _, err := os.Stat(rt.stagedPath(id)); err != nil {
		t.Fatal("staged bytes must be kept until a backup contains the upload")
	}
	uc := rt.userCatalog(u)
	uc.pubMu.Lock()
	uc.lastWrite = time.Now().Add(-publishQuietDelay)
	uc.pubMu.Unlock()
	rt.publishDueCatalogs()
	s.retirePublishedUploads()
	if _, ok := s.uploads[id]; ok {
		t.Fatal("upload not retired after its backup")
	}
	if _, err := os.Stat(rt.stagedPath(id)); !os.IsNotExist(err) {
		t.Fatal("staged bytes not removed after backup")
	}
	// A retried completion after retirement is answered by the receipt.
	again, err := call("upload_complete", map[string]string{"upload_id": id}, nil)
	if err != nil || str(again["object"].(map[string]any), "path") != "/Phone/2026/09/a.jpg" {
		t.Fatalf("receipt replay: %v %v", again, err)
	}
	_ = f
}
