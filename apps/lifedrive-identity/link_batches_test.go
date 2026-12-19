package main

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestLinkBatchesWaitForSenderAndSurviveRestart(t *testing.T) {
	rt, fake, owner := newFakeRuntime(t)
	newCatalog(t, rt, owner)
	share := &managedShare{Token: randomID(), UserID: owner.ID, Kind: "upload", Area: "files", Path: "/", PasswordHash: digest("test"),
		ExpiresAt: time.Now().Add(time.Hour).UTC().Format(time.RFC3339), MaxBytes: 1024, MaxViewers: 3}
	s := &service{cfg: rt.cfg, runtime: rt, state: &state{Version: catalogStateVersion, Users: map[string]*user{owner.ID: owner},
		Shares: map[string]*managedShare{share.Token: share}, Invitations: map[string]*invitation{}, Nonces: map[string]int64{}}}
	viewer, first, second := randomID(), randomID(), randomID()
	call := func(op, batch string, fields map[string]string) map[string]any {
		t.Helper()
		fields["op"], fields["token"], fields["viewer"], fields["password_hash"], fields["batch_id"] = op, share.Token, viewer, share.PasswordHash, batch
		packet, _ := json.Marshal(fields)
		result := s.linkUpload(string(packet))
		if result["link_error"] != nil {
			t.Fatalf("%s: %v", op, result)
		}
		return result
	}
	stage := func(batch, name string) string {
		t.Helper()
		fields := map[string]string{"name": name, "size": "1", "file_key": digest(name)}
		id := str(call("begin", batch, fields), "upload_id")
		call("write", batch, map[string]string{"upload_id": id, "offset": "0", "chunk": base64.StdEncoding.EncodeToString([]byte("x"))})
		for i := 0; i < 2; i++ {
			if got := call("complete", batch, map[string]string{"upload_id": id, "size": "1"}); got["storage_state"] != "staged" {
				t.Fatal(got)
			}
		}
		if got := call("begin", batch, fields); got["stored"] != true {
			t.Fatal("retry lost the staging receipt")
		}
		return id
	}
	a := stage(first, "a.txt")
	call("batch", first, map[string]string{"batch_action": "paused"})
	if _, next := s.nextLinkFile(); next != nil {
		t.Fatal("paused batch started importing")
	}
	stage(first, "b.txt")
	if _, next := s.nextLinkFile(); next != nil {
		t.Fatal("import before finish")
	}
	call("batch", first, map[string]string{"batch_action": "finish"})
	if id, _ := s.nextLinkFile(); id != a {
		t.Fatal("first delivery is not ready")
	}
	stage(second, "c.txt")
	if _, next := s.nextLinkFile(); next != nil {
		t.Fatal("second batch did not take priority")
	}
	if len(fake.content) != 0 || share.Uploads != 3 || len(s.state.LinkUploads) != 0 {
		t.Fatal("premature import, double charge or leaked admission")
	}
	recovered, err := loadState(filepath.Join(rt.cfg.StateDir, "state.json"), s.state.NodeID)
	if err != nil {
		t.Fatal(err)
	}
	s.state = recovered
	s.sweepIngress()
	if _, next := s.nextLinkFile(); next != nil {
		t.Fatal("restart released a live batch")
	}
	call("batch", second, map[string]string{"batch_action": "finish"})
	for i := 0; i < 3; i++ {
		s.mu.Lock()
		id, job := s.nextLinkFile()
		if job == nil {
			t.Fatal("lost delivery")
		}
		err = s.convertLinkFile(id, job)
		s.mu.Unlock()
		if err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(job.stagedPath(id)); err != nil {
			t.Fatal("file retired before catalog backup")
		}
	}
	if fake.rowCount(owner.CatalogMID, "deliveries") != 3 {
		t.Fatal("expected three deliveries")
	}
	if _, err := rt.publishCatalog(rt.userCatalog(owner)); err != nil {
		t.Fatal(err)
	}
	s.retirePublishedUploads()
	if len(s.state.LinkBatches) != 0 {
		t.Fatal("published batches not retired")
	}
}

func TestAbandonedLinkBatchReleasesOnlyAcceptedFiles(t *testing.T) {
	u := &user{ID: "owner", CatalogMID: "catalog", State: "active"}
	b := &linkBatch{UserID: u.ID, CatalogMID: u.CatalogMID, Paused: true, LastActivity: now() - linkBatchIdleSeconds - 1,
		Files: map[string]*queuedLinkFile{"accepted": {}}}
	s := &service{state: &state{Users: map[string]*user{u.ID: u}, LinkBatches: map[string]*linkBatch{"batch": b},
		LinkUploads: map[string]linkUpload{"partial": {Batch: "batch", Size: 2, Offset: 1}}}}
	if id, _ := s.nextLinkFile(); id != "accepted" {
		t.Fatal("incomplete or abandoned delivery selected incorrectly")
	}
	b.Files["accepted"].retryAfter = time.Now().Add(time.Minute)
	if _, next := s.nextLinkFile(); next != nil {
		t.Fatal("retry backoff ignored")
	}
}
