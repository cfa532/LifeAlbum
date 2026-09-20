//go:build measure

package main

// Live probes of a type-2 (database) MiMei on a staging node. They use a
// throwaway Leither identity and scratch MiMeis; no household data is read or
// written. Build with -tags measure and run on the node:
//
//	LIFEDRIVE_MEASURE_CONFIG=<private config> ./measure.test -test.v
import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/hprose/hprose-golang/v3/rpc/core"
)

func measureRuntime(t *testing.T) (*runtime, string, config) {
	path := os.Getenv("LIFEDRIVE_MEASURE_CONFIG")
	if path == "" {
		t.Skip("LIFEDRIVE_MEASURE_CONFIG not set")
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var cfg config
	if err := json.Unmarshal(raw, &cfg); err != nil {
		t.Fatal(err)
	}
	cfg.StateDir = t.TempDir() // throwaway authority, never the household's
	rt := newRuntime(cfg)
	sid, err := rt.login(&user{ID: "measure-" + randomID()[:12], State: "active"})
	if err != nil {
		t.Fatal(err)
	}
	return rt, sid, cfg
}

func scratchDatabase(t *testing.T, rt *runtime, sid string, cfg config) string {
	mid, err := rt.rpc.MMCreate(sid, cfg.AppID, "lifedrive.measure/v1", "measure-"+randomID()[:12], databaseType, cfg.PrivateRight)
	if err != nil {
		t.Fatalf("create scratch database: %v", err)
	}
	t.Cleanup(func() { _, _ = rt.rpc.MMDelVers(sid, mid) })
	return mid
}

// Semantics the catalog depends on: version history, the last alias,
// transactions, rollback and scan paging.
func TestProbeDatabaseSemantics(t *testing.T) {
	rt, sid, cfg := measureRuntime(t)
	mid := scratchDatabase(t, rt, sid, cfg)
	h, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err != nil {
		t.Fatal(err)
	}
	defer rt.rpc.MMClose(h)
	raw, err := rt.rpc.GetVar(sid, "mmversions", mid)
	t.Logf("versions before any backup: %#v err=%v", raw, err)
	for i := 1; i <= 3; i++ {
		if err := rt.rpc.Begin(h, 30); err != nil {
			t.Fatal(err)
		}
		if err := rt.rpc.Set(h, "revision", fmt.Sprint(i)); err != nil {
			t.Fatal(err)
		}
		for _, k := range []string{"k1", "k2", "k3", "k4", "k5"} {
			if _, err := rt.rpc.Hset(h, "rows", k, fmt.Sprintf("%s@%d", k, i)); err != nil {
				t.Fatal(err)
			}
		}
		if err := rt.rpc.Commit(h); err != nil {
			t.Fatal(err)
		}
		ver, err := rt.rpc.MMBackup(sid, mid, fmt.Sprintf("probe %d", i))
		raw, verr := rt.rpc.GetVar(sid, "mmversions", mid)
		t.Logf("backup %d -> version %q err=%v; mmversions=%#v err=%v", i, ver, err, raw, verr)
	}
	for _, version := range []string{"last", "7", "13", "19"} {
		guard(t, "open "+version, func() {
			v, err := rt.rpc.MMOpen(sid, mid, version)
			if err != nil {
				t.Logf("open %s: %v", version, err)
				return
			}
			rev, err := rt.rpc.Get(v, "revision")
			row, err2 := rt.rpc.Hget(v, "rows", "k1")
			_ = rt.rpc.MMClose(v)
			t.Logf("version %s: revision=%v (err=%v) k1=%v (err=%v)", version, rev, err, row, err2)
		})
	}
	page, err := rt.rpc.Hscan(h, "rows", "", "", 2, false)
	t.Logf("scan from start limit 2: %+v err=%v", page, err)
	page, err = rt.rpc.Hscan(h, "rows", "k2", "", 2, false)
	t.Logf("scan after k2 limit 2: %+v err=%v", page, err)
	page, err = rt.rpc.Hscan(h, "rows", "k5", "", 2, false)
	t.Logf("scan after last row: %+v err=%v", page, err)
	guard(t, "missing field", func() {
		missing, err := rt.rpc.Hget(h, "rows", "absent")
		t.Logf("missing field: %#v err=%v", missing, err)
	})
	guard(t, "missing hash", func() {
		missingHash, err := rt.rpc.Hscan(h, "absent-hash", "", "", 2, false)
		t.Logf("missing hash scan: %+v err=%v", missingHash, err)
	})
	guard(t, "missing key", func() {
		value, err := rt.rpc.Get(h, "absent-key")
		t.Logf("missing key: %#v err=%v", value, err)
	})
	if err := rt.rpc.Begin(h, 30); err != nil {
		t.Fatal(err)
	}
	if _, err := rt.rpc.Hset(h, "rows", "rolled-back", "1"); err != nil {
		t.Fatal(err)
	}
	guard(t, "rollback", func() { t.Logf("Rollback error: %v", rt.rpc.Rollback(h)) })
	guard(t, "after rollback", func() {
		value, err := rt.rpc.Hget(h, "rows", "rolled-back")
		t.Logf("after rollback: %#v err=%v", value, err)
	})
	// Does an unfinished transaction block a later Begin on a new handle?
	h2, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err == nil {
		err = rt.rpc.Begin(h2, 5)
		t.Logf("begin on second handle while first is open: %v", err)
		if err == nil {
			_ = rt.rpc.Commit(h2)
		}
		_ = rt.rpc.MMClose(h2)
	}
	_, err = rt.rpc.MMDelVers(sid, mid, "7")
	raw, _ = rt.rpc.GetVar(sid, "mmversions", mid)
	t.Logf("after deleting version 1: err=%v mmversions=%#v", err, raw)
	_, err = rt.rpc.MMAddRef(sid, mid, "bafkreigh2akiscaildcqabsyg3dfr6chu3fgpregiymsck7e7aqa4s52zy")
	t.Logf("MMAddRef of a raw CID: %v", err)
	_, err = rt.rpc.MMDelRef(sid, mid, "bafkreigh2akiscaildcqabsyg3dfr6chu3fgpregiymsck7e7aqa4s52zy")
	t.Logf("MMDelRef of a raw CID: %v", err)
}

// Whether commit cost follows row count or stored bytes.
func TestMeasureCommitByRowSize(t *testing.T) {
	rt, sid, cfg := measureRuntime(t)
	for _, width := range []int{60, 600} {
		mid := scratchDatabase(t, rt, sid, cfg)
		h, err := rt.rpc.MMOpen(sid, mid, "cur")
		if err != nil {
			t.Fatal(err)
		}
		filler := strings.Repeat("x", width)
		const rows = 20000
		for base := 0; base < rows; base += 1000 {
			if err := rt.rpc.Begin(h, 120); err != nil {
				t.Fatal(err)
			}
			for n := base; n < base+1000; n++ {
				if _, err := rt.rpc.Hset(h, "objects", "n"+strconv.FormatUint(uint64(n+1), 36), filler); err != nil {
					t.Fatal(err)
				}
			}
			if err := rt.rpc.Commit(h); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := rt.rpc.MMBackup(sid, mid, "bulk"); err != nil {
			t.Fatal(err)
		}
		times := []time.Duration{}
		for i := 0; i < 3; i++ {
			if err := rt.rpc.Begin(h, 30); err != nil {
				t.Fatal(err)
			}
			if _, err := rt.rpc.Hset(h, "objects", "change", fmt.Sprint(i)); err != nil {
				t.Fatal(err)
			}
			if err := rt.rpc.Commit(h); err != nil {
				t.Fatal(err)
			}
			start := time.Now()
			if _, err := rt.rpc.MMBackup(sid, mid, "one change"); err != nil {
				t.Fatal(err)
			}
			times = append(times, time.Since(start).Round(time.Millisecond))
		}
		_ = rt.rpc.MMClose(h)
		t.Logf("rows=%d value_bytes=%d one-change backups=%v", rows, width, times)
	}
}

func guard(t *testing.T, name string, fn func()) {
	defer func() {
		if r := recover(); r != nil {
			t.Logf("%s: binding panicked: %v", name, r)
		}
	}()
	fn()
}

// Which reference form MMAddRef accepts, and whether references survive a
// backup. Uses a file this test adds to IPFS itself.
func TestProbeReferences(t *testing.T) {
	rt, sid, cfg := measureRuntime(t)
	mid := scratchDatabase(t, rt, sid, cfg)
	client := core.NewClient(strings.TrimRight(cfg.Upstream, "/") + "/webapi/")
	var extra struct {
		MMGetRef func(string, string, string) (map[string]int, error)
	}
	client.UseService(&extra)
	file := filepath.Join(t.TempDir(), "probe")
	if err := os.WriteFile(file, []byte("lifedrive reference probe "+randomID()), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(filepath.Dir(file), 0755); err != nil {
		t.Fatal(err)
	}
	cid, err := rt.rpc.IpfsAdd(sid, file)
	t.Logf("IpfsAdd -> %q err=%v", cid, err)
	h, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err != nil {
		t.Fatal(err)
	}
	defer rt.rpc.MMClose(h)
	refs := func(label, version string) {
		guard(t, "refs "+label, func() {
			got, err := extra.MMGetRef(sid, mid, version)
			t.Logf("%s: refs(%s)=%v err=%v", label, version, got, err)
		})
	}
	for _, attempt := range []struct{ label, first, id string }{
		{"session+cid", sid, cid},
		{"handle+cid", h, cid},
		{"session+ipfs/cid", sid, "ipfs/" + cid},
		{"session+/ipfs/cid", sid, "/ipfs/" + cid},
	} {
		guard(t, attempt.label, func() {
			n, err := rt.rpc.MMAddRef(attempt.first, mid, attempt.id)
			t.Logf("MMAddRef %s: count=%d err=%v", attempt.label, n, err)
		})
	}
	refs("after add", "cur")
	if _, err := rt.rpc.MMBackup(sid, mid, "refs"); err != nil {
		t.Fatal(err)
	}
	refs("after backup", "last")
	refs("after backup", "cur")
	guard(t, "second add", func() {
		n, err := rt.rpc.MMAddRef(sid, mid, cid)
		t.Logf("second MMAddRef of same cid: count=%d err=%v", n, err)
	})
	refs("after second add", "cur")
	guard(t, "del", func() {
		n, err := rt.rpc.MMDelRef(sid, mid, cid)
		t.Logf("MMDelRef: count=%d err=%v", n, err)
	})
	refs("after one delete", "cur")
	refs("after one delete", "last")
	guard(t, "del2", func() {
		n, err := rt.rpc.MMDelRef(sid, mid, cid)
		t.Logf("second MMDelRef: count=%d err=%v", n, err)
	})
	refs("after second delete", "cur")
	if _, err := rt.rpc.MMBackup(sid, mid, "refs removed"); err != nil {
		t.Fatal(err)
	}
	refs("after second backup", "last")
}

// Whether a referenced, IpfsAdd-imported file survives deleting the source
// file, and whether backups succeed with references present.
func TestProbeReferenceBackup(t *testing.T) {
	rt, sid, cfg := measureRuntime(t)
	client := core.NewClient(strings.TrimRight(cfg.Upstream, "/") + "/webapi/")
	var extra struct {
		MMGetRef func(string, string, string) (map[string]int, error)
	}
	client.UseService(&extra)
	dir, err := os.MkdirTemp("/tmp", "lifedrive-probe-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	_ = os.Chmod(dir, 0755)
	file := filepath.Join(dir, "probe")
	payload := []byte(strings.Repeat("lifedrive reference probe "+randomID()+"\n", 20000))
	if err := os.WriteFile(file, payload, 0644); err != nil {
		t.Fatal(err)
	}
	cid, err := rt.rpc.IpfsAdd(sid, file)
	t.Logf("IpfsAdd %d bytes -> %q err=%v", len(payload), cid, err)
	read := func(label string) {
		guard(t, label, func() {
			h, err := rt.rpc.MMOpenUrl(sid, "ipfs/"+cid)
			if err != nil {
				t.Logf("%s: open: %v", label, err)
				return
			}
			defer rt.rpc.MMClose(h)
			size, err := rt.rpc.MFGetSize(h)
			b, err2 := rt.rpc.MFGetData(h, int64(len(payload))-100, 100)
			t.Logf("%s: size=%d err=%v tail_ok=%v err2=%v", label, size, err, string(b) == string(payload[len(payload)-100:]), err2)
		})
	}
	read("before delete")
	for _, variant := range []string{"empty db", "one ref", "ref then backup twice"} {
		mid := scratchDatabase(t, rt, sid, cfg)
		h, err := rt.rpc.MMOpen(sid, mid, "cur")
		if err != nil {
			t.Fatal(err)
		}
		_ = rt.rpc.Begin(h, 30)
		_, _ = rt.rpc.Hset(h, "objects", "n1", "x")
		_ = rt.rpc.Commit(h)
		if variant != "empty db" {
			n, err := rt.rpc.MMAddRef(sid, mid, cid)
			t.Logf("%s: MMAddRef count=%d err=%v", variant, n, err)
		}
		for _, handleFirst := range []bool{false, true} {
			first := sid
			if handleFirst {
				first = h
			}
			guard(t, "backup", func() {
				ver, err := rt.rpc.MMBackup(first, mid, variant)
				t.Logf("%s: MMBackup(handle=%v) -> %q err=%v", variant, handleFirst, ver, err)
			})
		}
		guard(t, "getref", func() {
			got, err := extra.MMGetRef(sid, mid, "last")
			t.Logf("%s: refs(last)=%v err=%v", variant, got, err)
		})
		_ = rt.rpc.MMClose(h)
	}
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	read("after deleting the source file")
}

// Read-only: can a household user's session open content by CID? Uses a copy
// of the user's existing authority key in a temporary state directory.
func TestProbeHouseholdCIDRead(t *testing.T) {
	path := os.Getenv("LIFEDRIVE_MEASURE_CONFIG")
	if path == "" {
		t.Skip("LIFEDRIVE_MEASURE_CONFIG not set")
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var cfg config
	if err := json.Unmarshal(raw, &cfg); err != nil {
		t.Fatal(err)
	}
	st, err := loadState(filepath.Join(cfg.StateDir, "state.json"), cfg.NodeID)
	if err != nil {
		t.Fatal(err)
	}
	var u *user
	for _, candidate := range st.Users {
		u = candidate
	}
	key, err := os.ReadFile(filepath.Join(cfg.StateDir, "authorities", u.ID, "authority.key"))
	if err != nil {
		t.Fatal(err)
	}
	cfg.StateDir = t.TempDir()
	if err := os.MkdirAll(filepath.Join(cfg.StateDir, "authorities", u.ID), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cfg.StateDir, "authorities", u.ID, "authority.key"), key, 0600); err != nil {
		t.Fatal(err)
	}
	rt := newRuntime(cfg)
	copyUser := *u
	sid, err := rt.login(&copyUser)
	if err != nil {
		t.Fatal(err)
	}
	cid := os.Getenv("PROBE_CID")
	for _, source := range []string{"ipfs/" + cid, "/ipfs/" + cid} {
		guard(t, source, func() {
			h, err := rt.rpc.MMOpenUrl(sid, source)
			if err != nil {
				t.Logf("MMOpenUrl %s: %v", source, err)
				return
			}
			size, err := rt.rpc.MFGetSize(h)
			_ = rt.rpc.MMClose(h)
			t.Logf("MMOpenUrl %s: size=%d err=%v", source, size, err)
		})
	}
	guard(t, "stat", func() {
		stat, err := rt.rpc.FilesStat(sid, "ipfs/"+cid)
		t.Logf("FilesStat ipfs/cid: %v err=%v", stat != nil, err)
	})
	guard(t, "legacy", func() {
		links, err := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", "/"))
		t.Logf("legacy drive listing: entries=%d err=%v", len(links), err)
	})
}

// Reading content through the MiMei that references it.
func TestProbeMacFileRead(t *testing.T) {
	rt, sid, cfg := measureRuntime(t)
	client := core.NewClient(strings.TrimRight(cfg.Upstream, "/") + "/webapi/")
	var extra struct {
		MFOpenMacFile func(string, string, string) (string, error)
	}
	client.UseService(&extra)
	dir, err := os.MkdirTemp("/tmp", "lifedrive-probe-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	_ = os.Chmod(dir, 0755)
	payload := []byte(strings.Repeat("mac file probe "+randomID()+"\n", 50000))
	file := filepath.Join(dir, "probe")
	if err := os.WriteFile(file, payload, 0644); err != nil {
		t.Fatal(err)
	}
	cid, err := rt.rpc.IpfsAdd(sid, file)
	if err != nil {
		t.Fatal(err)
	}
	other := filepath.Join(dir, "other")
	_ = os.WriteFile(other, []byte("unreferenced "+randomID()), 0644)
	unreferenced, _ := rt.rpc.IpfsAdd(sid, other)
	mid := scratchDatabase(t, rt, sid, cfg)
	h, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err != nil {
		t.Fatal(err)
	}
	defer rt.rpc.MMClose(h)
	open := func(label, first, id string) {
		guard(t, label, func() {
			fh, err := extra.MFOpenMacFile(first, mid, id)
			if err != nil {
				t.Logf("%s: open: %v", label, err)
				return
			}
			defer rt.rpc.MMClose(fh)
			size, err := rt.rpc.MFGetSize(fh)
			start := time.Now()
			b, err2 := rt.rpc.MFGetData(fh, int64(len(payload))-524288, 524288)
			t.Logf("%s: size=%d (want %d) err=%v range_ok=%v read=%s err2=%v", label, size, len(payload), err, string(b) == string(payload[len(payload)-524288:]), time.Since(start).Round(time.Millisecond), err2)
		})
	}
	open("before reference", sid, cid)
	if _, err := rt.rpc.MMAddRef(sid, mid, cid); err != nil {
		t.Fatal(err)
	}
	open("referenced, cur, session", sid, cid)
	open("referenced, cur, handle", h, cid)
	open("unreferenced cid", sid, unreferenced)
	if _, err := rt.rpc.MMBackup(sid, mid, "ref"); err != nil {
		t.Fatal(err)
	}
	open("referenced after backup", sid, cid)
	_ = os.Remove(file)
	open("after deleting source file", sid, cid)
	stat, err := rt.rpc.FilesStat(sid, "ipfs/"+cid)
	t.Logf("FilesStat ipfs/cid: %+v err=%v", stat, err)
}

func TestProbeReadViaFilesAndBackupRefs(t *testing.T) {
	rt, sid, cfg := measureRuntime(t)
	dir, err := os.MkdirTemp("/tmp", "lifedrive-probe-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	_ = os.Chmod(dir, 0755)
	payload := []byte(strings.Repeat("files probe "+randomID()+"\n", 50000))
	file := filepath.Join(dir, "probe")
	if err := os.WriteFile(file, payload, 0644); err != nil {
		t.Fatal(err)
	}
	cid, err := rt.rpc.IpfsAdd(sid, file)
	if err != nil {
		t.Fatal(err)
	}
	stage := "/lifedrive-probe-" + randomID()[:10]
	target := stage + "/file"
	if err := rt.rpc.FilesMkdir(sid, stage, false); err != nil {
		t.Logf("mkdir: %v", err)
	}
	defer func() { t.Logf("cleanup: %v", rt.rpc.FilesRm(sid, stage, true, true)) }()
	if err := rt.rpc.FilesCopy(sid, "ipfs/"+cid, target, false); err != nil {
		t.Logf("FilesCopy: %v", err)
	}
	for _, source := range []string{target, "files" + target, "mfs" + target} {
		guard(t, source, func() {
			h, err := rt.rpc.MMOpenUrl(sid, source)
			if err != nil {
				t.Logf("MMOpenUrl %s: %v", source, err)
				return
			}
			defer rt.rpc.MMClose(h)
			b, err := rt.rpc.MFGetData(h, 0, 64)
			t.Logf("MMOpenUrl %s: ok=%v err=%v", source, string(b) == string(payload[:64]), err)
		})
	}
	// Backups with a fresh reference, immediately and after a pause.
	for _, pause := range []time.Duration{0, 3 * time.Second} {
		mid := scratchDatabase(t, rt, sid, cfg)
		h, err := rt.rpc.MMOpen(sid, mid, "cur")
		if err != nil {
			t.Fatal(err)
		}
		fresh := filepath.Join(dir, "fresh-"+randomID()[:6])
		_ = os.WriteFile(fresh, []byte(strings.Repeat(randomID(), 40000)), 0644)
		freshCID, err := rt.rpc.IpfsAdd(sid, fresh)
		if err != nil {
			t.Fatal(err)
		}
		time.Sleep(pause)
		n, err := rt.rpc.MMAddRef(sid, mid, freshCID)
		ver, berr := rt.rpc.MMBackup(sid, mid, "fresh ref")
		t.Logf("pause=%s add=%d err=%v backup=%q err=%v", pause, n, err, ver, berr)
		_ = rt.rpc.Begin(h, 30)
		_, _ = rt.rpc.Hset(h, "objects", "n1", "x")
		_ = rt.rpc.Commit(h)
		ver, berr = rt.rpc.MMBackup(sid, mid, "row after ref")
		t.Logf("pause=%s backup after a row write=%q err=%v", pause, ver, berr)
		_ = rt.rpc.MMClose(h)
	}
}

// The catalog implementation against real Leither: rows, references, reload,
// batched backup, gateway reads and purge, on a throwaway identity.
func TestLiveCatalog(t *testing.T) {
	path := os.Getenv("LIFEDRIVE_MEASURE_CONFIG")
	if path == "" {
		t.Skip("LIFEDRIVE_MEASURE_CONFIG not set")
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var cfg config
	if err := json.Unmarshal(raw, &cfg); err != nil {
		t.Fatal(err)
	}
	cfg.StateDir = t.TempDir()
	rt := newRuntime(cfg)
	u := &user{ID: "measure-" + randomID()[:12], State: "active", DriveMID: "unused-drive"}
	sid, err := rt.login(u)
	if err != nil {
		t.Fatal(err)
	}
	mid := scratchDatabase(t, rt, sid, cfg)
	u.CatalogMID = mid
	dir, _ := os.MkdirTemp("/tmp", "lifedrive-live-")
	defer os.RemoveAll(dir)
	_ = os.Chmod(dir, 0755)
	payload := []byte(strings.Repeat("live catalog "+randomID()+"\n", 60000))
	file := filepath.Join(dir, "a.bin")
	_ = os.WriteFile(file, payload, 0644)
	cid, err := rt.rpc.IpfsAdd(sid, file)
	if err != nil {
		t.Fatal(err)
	}
	attach := func(p, op string) {
		if _, err := rt.writeCatalog(u, op, "", func(tx *catalogTx) (map[string]any, error) {
			o, err := tx.attach("files", p, "", cid, "file", int64(len(payload)), "")
			if err != nil {
				return nil, err
			}
			view, err := catalogView(tx, o)
			return map[string]any{"object": view}, err
		}); err != nil {
			t.Fatalf("attach %s: %v", p, err)
		}
	}
	start := time.Now()
	attach("/Docs/a.bin", "op1")
	attach("/Docs/copy.bin", "op2")
	t.Logf("two attaches with folder creation: %s", time.Since(start).Round(time.Millisecond))
	client := core.NewClient(strings.TrimRight(cfg.Upstream, "/") + "/webapi/")
	var extra struct {
		MMGetRef func(string, string, string) (map[string]int, error)
	}
	client.UseService(&extra)
	refs, _ := extra.MMGetRef(sid, mid, "cur")
	t.Logf("references after two objects: %d (want 2)", refs[cid])
	// A fresh runtime reloads everything from the database with Hscan only.
	fresh := newRuntime(cfg)
	fresh.sessions = rt.sessions
	var objects int
	var revision uint64
	if err := fresh.readCatalog(u, func(ix *catalogIndex) error { objects, revision = len(ix.objects), ix.revision; return nil }); err != nil {
		t.Fatal(err)
	}
	t.Logf("reloaded: objects=%d revision=%d", objects, revision)
	fu := *u
	fu.CatalogArea = "files"
	read, err := fresh.catalogEntry(&fu, "file_read", map[string]string{"path": "/Docs/a.bin", "start": fmt.Sprint(len(payload) - 1000), "count": "524288"})
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("gateway tail read ok=%v eof=%v", string(read["bytes"].([]byte)) == string(payload[len(payload)-1000:]), read["eof"])
	uc := fresh.userCatalog(u)
	start = time.Now()
	published, err := fresh.publishCatalog(uc)
	t.Logf("batched backup: published=%d err=%v took=%s", published, err, time.Since(start).Round(time.Millisecond))
	if _, err := fresh.catalogEntry(&fu, "object_trash", map[string]string{"path": "/Docs/copy.bin", "operation_id": "t1"}); err != nil {
		t.Fatal(err)
	}
	trash, err := fresh.catalogEntry(&fu, "trash_list", map[string]string{})
	if err != nil {
		t.Fatal(err)
	}
	item := trash["objects"].([]map[string]any)[0]
	if _, err := fresh.catalogEntry(&fu, "object_purge", map[string]string{"trash_path": str(item, "trash_path"), "operation_id": "p1"}); err != nil {
		t.Fatal(err)
	}
	refs, _ = extra.MMGetRef(sid, mid, "cur")
	t.Logf("references after purging one: %d (want 1)", refs[cid])
	search, err := fresh.catalogEntry(&fu, "drive_search", map[string]string{"query": "A.B"})
	t.Logf("search a.b: %d result(s) err=%v", len(search["objects"].([]map[string]any)), err)
	_ = os.Remove(file)
	read, err = fresh.catalogEntry(&fu, "file_read", map[string]string{"path": "/Docs/a.bin", "start": "0", "count": "64"})
	t.Logf("read after deleting the ingress file: ok=%v err=%v", err == nil && string(read["bytes"].([]byte)) == string(payload[:64]), err)
}

// A backup taken while transactions commit must hold whole transactions: if
// "last" says revision R, every row written at or before R is in it.
func TestProbeBackupDuringWrites(t *testing.T) {
	rt, sid, cfg := measureRuntime(t)
	mid := scratchDatabase(t, rt, sid, cfg)
	h, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err != nil {
		t.Fatal(err)
	}
	for base := 0; base < 20000; base += 1000 {
		_ = rt.rpc.Begin(h, 120)
		for n := base; n < base+1000; n++ {
			_, _ = rt.rpc.Hset(h, "filler", fmt.Sprint(n), strings.Repeat("x", 80))
		}
		_ = rt.rpc.Commit(h)
	}
	_, _ = rt.rpc.Hset(h, "meta", "revision", "0")
	if _, err := rt.rpc.MMBackup(sid, mid, "base"); err != nil {
		t.Fatal(err)
	}
	for round := 0; round < 3; round++ {
		done := make(chan error, 1)
		go func() { _, err := rt.rpc.MMBackup(sid, mid, "during writes"); done <- err }()
		written := 0
	loop:
		for rev := round*1000 + 1; ; rev++ {
			select {
			case err := <-done:
				if err != nil {
					t.Fatal(err)
				}
				break loop
			default:
			}
			_ = rt.rpc.Begin(h, 30)
			for k := 0; k < 5; k++ {
				_, _ = rt.rpc.Hset(h, "rows", fmt.Sprintf("%d-%d", rev, k), fmt.Sprint(rev))
			}
			_, _ = rt.rpc.Hset(h, "meta", "revision", strconv.FormatUint(uint64(rev), 36))
			if err := rt.rpc.Commit(h); err != nil {
				t.Fatal(err)
			}
			written++
		}
		last, err := rt.rpc.MMOpen(sid, mid, "last")
		if err != nil {
			t.Fatal(err)
		}
		meta, _ := catalogMeta(rt, last)
		published, _ := strconv.ParseUint(meta["revision"], 36, 64)
		present := map[string]bool{}
		_ = catalogScan(rt, last, "rows", func(field, _ string) error { present[field] = true; return nil })
		_ = rt.rpc.MMClose(last)
		extra := 0
		for field := range present {
			var rev, k int
			fmt.Sscanf(field, "%d-%d", &rev, &k)
			if uint64(rev) > published {
				extra++
			}
		}
		t.Logf("round %d: %d transactions during the backup; last revision=%d; rows of later revisions in last=%d", round, written, published, extra)
	}
	_ = rt.rpc.MMClose(h)
}

// How the loopback gateway serves ranges: cost at the start of a file versus
// deep inside it, and what a 1 MB client span costs as two 512 KB reads.
func TestProbeGatewayRanges(t *testing.T) {
	rt, sid, _ := measureRuntime(t)
	dir, err := os.MkdirTemp("/tmp", "lifedrive-range-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	_ = os.Chmod(dir, 0755)
	const size = 48 << 20
	payload := make([]byte, size)
	for i := range payload {
		payload[i] = byte(i * 7)
	}
	file := filepath.Join(dir, "clip.bin")
	if err := os.WriteFile(file, payload, 0644); err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	cid, err := rt.rpc.IpfsAdd(sid, file)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("IpfsAdd of %d MB took %s", size>>20, time.Since(start).Round(time.Millisecond))
	read := func(offset, count int64) time.Duration {
		begin := time.Now()
		b, err := rt.readContent(cid, offset, count)
		took := time.Since(begin)
		if err != nil || int64(len(b)) != count {
			t.Fatalf("read at %d: %d bytes err=%v", offset, len(b), err)
		}
		return took
	}
	for _, offset := range []int64{0, 1 << 20, 8 << 20, 24 << 20, 40 << 20} {
		first := read(offset, 512<<10)
		second := read(offset+(512<<10), 512<<10)
		t.Logf("offset %2d MB: two 512 KB reads = %s + %s (one 1 MB client span)",
			offset>>20, first.Round(time.Millisecond), second.Round(time.Millisecond))
	}
	// Sequential streaming of the first 8 MB, the way playback starts.
	begin := time.Now()
	for offset := int64(0); offset < 8<<20; offset += 512 << 10 {
		read(offset, 512<<10)
	}
	t.Logf("sequential first 8 MB in 512 KB reads: %s", time.Since(begin).Round(time.Millisecond))
	begin = time.Now()
	for offset := int64(0); offset < 8<<20; offset += 4 << 20 {
		read(offset, 4<<20)
	}
	t.Logf("same 8 MB in 4 MB reads: %s", time.Since(begin).Round(time.Millisecond))
}

// What one MApp entry costs, since every client span is served inside one.
func TestProbeMAppEntryCost(t *testing.T) {
	rt, _, cfg := measureRuntime(t)
	times := []time.Duration{}
	for i := 0; i < 10; i++ {
		start := time.Now()
		_, err := rt.rpc.RunMApp("health", map[string]string{"aid": cfg.AppID, "ver": rt.appVersion(), "entry": "health"}, []any{})
		if err != nil {
			t.Fatalf("health: %v", err)
		}
		times = append(times, time.Since(start).Round(time.Millisecond))
	}
	t.Logf("MApp health entries: %v", times)
}
