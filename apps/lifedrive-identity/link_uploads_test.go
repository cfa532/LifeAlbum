package main

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"testing"
	"time"
)

func TestLinkUploadSetupWhileDriveIsLocked(t *testing.T) {
	owner := &user{ID: "owner", State: "active", DriveMID: "drive", CatalogMID: "catalog"}
	share := &managedShare{
		Token: randomID(), UserID: owner.ID, Kind: "upload", PasswordHash: digest("test"),
		ExpiresAt: time.Now().Add(time.Hour).UTC().Format(time.RFC3339), MaxBytes: 1024, MaxViewers: 10,
	}
	cfg := config{StateDir: t.TempDir(), LinkUploadSpool: t.TempDir()}
	rt := &runtime{cfg: cfg, sessions: map[string]session{owner.ID: {sid: "test", expires: time.Now().Add(time.Hour)}}}
	rt.rpc.MMOpen = func(_ string, mid string, _ string) (string, error) {
		if mid != "catalog" {
			return "", errors.New("unexpected MiMei upload")
		}
		return "catalog-handle", nil
	}
	rt.rpc.MMClose = func(string) error { return nil }
	rt.rpc.Hscan = func(handle, key, start, match string, count int, inclusive bool) ([]catalogPair, error) {
		if handle != "catalog-handle" || key != "ops" || !inclusive {
			t.Errorf("upload setup tried to scan %s from %q", key, start)
		}
		return nil, nil
	}
	s := &service{cfg: cfg, runtime: rt, state: &state{
		Users: map[string]*user{owner.ID: owner}, Shares: map[string]*managedShare{share.Token: share},
	}}
	s.mu.Lock()
	unlock := s.lockDrive(owner.DriveMID)
	s.mu.Unlock()
	defer unlock()
	values := map[string]string{
		"op": "begin", "token": share.Token, "viewer": randomID(), "password_hash": share.PasswordHash,
		"name": "file.bin", "size": "5", "file_key": digest("file"),
	}
	perform := func() map[string]any {
		packet, _ := json.Marshal(values)
		return s.linkUpload(string(packet))
	}
	result := make(chan map[string]any, 1)
	go func() { result <- perform() }()
	var id string
	select {
	case begun := <-result:
		id = str(begun, "upload_id")
		if !shareToken(id) || number(begun["next_offset"]) != 0 {
			t.Fatalf("setup failed: %v", begun)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("upload setup waited for the drive lock")
	}

	values["op"], values["upload_id"], values["offset"] = "write", id, "0"
	values["chunk"] = base64.StdEncoding.EncodeToString([]byte("probe"))
	if written := perform(); number(written["next_offset"]) != 5 {
		t.Fatalf("local chunk was not acknowledged: %v", written)
	}
	up := s.state.LinkUploads[id]
	up.Offset = 0
	s.state.LinkUploads[id] = up
	values["op"] = "begin"
	if resumed := perform(); str(resumed, "upload_id") != id || number(resumed["next_offset"]) != 5 {
		t.Fatalf("did not resume from the staged bytes: %v", resumed)
	}
	rt.rpc.IpfsAdd = func(_ string, path string) (string, error) {
		data, err := os.ReadFile(path)
		if err != nil || string(data) != "probe" {
			t.Fatalf("import saw %q, %v", data, err)
		}
		return "content-id", nil
	}
	if _, err := rt.linkUploadCID("test", id, up); err != nil {
		t.Fatal(err)
	}
	values["op"] = "abort"
	if aborted := perform(); aborted["state"] != "aborted" {
		t.Fatalf("did not abort staging: %v", aborted)
	}
	if _, err := os.Stat(up.stagedPath(id)); !os.IsNotExist(err) {
		t.Fatalf("aborted staging file still available: %v", err)
	}
}

func TestColdLinkUploadReceipts(t *testing.T) {
	owner := &user{ID: "owner", CatalogMID: "catalog"}
	share := &managedShare{Token: "link", Uploads: 1}
	path := pendingRoot + "/link/file"
	receipt := catalogReceipt{Expires: now() + 60, Result: catalogJSON(map[string]any{
		"pending_path": path, "file_key": "key", "viewer_hash": digest("viewer"),
		"original": "file", "size": 10,
	})}
	hold := catalogPair{Field: "hold:upload", Value: catalogEncodeReceipt(receipt)}
	delivery := catalogPair{Field: path, Value: catalogJSON(catalogDelivery{
		Path: path, CID: "QmYwAPJzv5CZsnAzt8auVZRnGiVZUBdkTyrp7uMRFJG5sc",
	})}
	rt := &runtime{sessions: map[string]session{owner.ID: {sid: "test", expires: time.Now().Add(time.Hour)}}}
	rt.rpc.MMOpen = func(string, string, string) (string, error) { return "handle", nil }
	rt.rpc.MMClose = func(string) error { return nil }
	rt.rpc.Hscan = func(_ string, key, start, _ string, count int, inclusive bool) ([]catalogPair, error) {
		if !inclusive {
			t.Fatal("initial lookup excluded the starting row")
		}
		switch {
		case key == "ops" && start == "hold:" && count == catalogScanPage:
			return []catalogPair{hold, {Field: "unrelated", Value: "unused"}}, nil
		case key == "deliveries" && start == pendingRoot+"/link/":
			return []catalogPair{delivery}, nil
		case key == "ops" && (start == hold.Field || start == "hold:missing") && count == 1:
			return []catalogPair{hold}, nil
		}
		t.Fatalf("unexpected scan of %s starting at %q", key, start)
		return nil, nil
	}
	done, err := rt.completedLinkFile(owner, share, "viewer", "key", "", "file", 10)
	if err != nil || done["held_for_owner"] != true {
		t.Fatalf("cold retry did not recognize a held delivery: %v, %v", done, err)
	}
	held, err := rt.linkUploadHoldReceipt(owner, "upload")
	if err != nil || str(held, "pending_path") != path {
		t.Fatalf("cold resume did not find its exact receipt: %v, %v", held, err)
	}
	if missing, err := rt.linkUploadHoldReceipt(owner, "missing"); err != nil || missing != nil {
		t.Fatalf("missing receipt should be absent: %v, %v", missing, err)
	}
}
