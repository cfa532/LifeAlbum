package main

import (
	"errors"
	"strings"
	"testing"
)

// Storage RPC fault injection checks the public commit boundary, not merely
// the response shape. Unpublished changes must never destroy the last copy.
func TestUploadReplacementCommitBoundary(t *testing.T) {
	for _, scenario := range []struct {
		name, fail        string
		expected, staged  string
		size              int64
		folder, wantError bool
		want              string
	}{
		{name: "replace", expected: "old", staged: "old", size: 3, want: "new"},
		{name: "stale version", expected: "stale", staged: "old", size: 3, wantError: true, want: "old"},
		{name: "truncated upload", expected: "old", staged: "old", size: 2, wantError: true, want: "old"},
		{name: "folder", expected: "old", staged: "old", size: 3, folder: true, wantError: true, want: "old"},
		{name: "create collision", staged: "old", size: 3, wantError: true, want: "old"},
		{name: "scratch failure", fail: "backup", expected: "old", staged: "old", size: 3, wantError: true, want: "old"},
		{name: "copy failure", fail: "copy", expected: "old", staged: "old", size: 3, wantError: true, want: "old"},
		{name: "flush failure", fail: "flush", expected: "old", staged: "old", size: 3, wantError: true, want: "old"},
		{name: "commit failure", fail: "commit", expected: "old", staged: "old", size: 3, wantError: true, want: "old"},
		{name: "lost commit reply", fail: "reply", expected: "old", staged: "old", size: 3, wantError: true, want: "new"},
		{name: "stale working tree", expected: "old", staged: "uncommitted-other", size: 3, want: "new"},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			u := &user{DriveMID: "driveabcdefgh", State: "active"}
			published, stage := "old", scenario.staged
			commitAttempted := false
			rt := &runtime{}
			configureStagingCleanup(t, rt)
			missing := errors.New("not found")
			rt.rpc.MFGetSize = func(string) (int64, error) { return scenario.size, nil }
			rt.rpc.FilesStat = func(_ string, p string) (any, error) {
				if strings.Contains(p, ":last/") {
					return map[string]any{"hash": published}, nil
				}
				if p == workRoot(u) || p == workPath(u, "/") {
					return map[string]any{"hash": "root"}, nil
				}
				if p == workPath(u, "/backup.dat") && stage != "" {
					return map[string]any{"hash": stage}, nil
				}
				return nil, missing
			}
			rt.rpc.FilesLs = func(string, string) ([]lsLink, error) {
				typ := 2
				if scenario.folder {
					typ = 1
				}
				return []lsLink{{Name: "backup.dat", Hash: published, Type: typ}}, nil
			}
			rt.rpc.FilesMkdir = func(string, string, bool) error { return nil }
			rt.rpc.FilesRm = func(sid string, p string, _ bool, flush bool) error {
				if sid != "node-maintenance" || flush || !strings.HasPrefix(p, workRoot(u)) {
					t.Fatal("cleanup must use local maintenance authority only on unpublished staging")
				}
				if p == workPath(u, "/backup.dat") && !commitAttempted && published != "old" {
					t.Fatal("published file changed before commit")
				}
				stage = ""
				return nil
			}
			rt.rpc.FilesCopy = func(sid string, src, dst string, _ bool) error {
				if sid != "session" {
					t.Fatal("copy must retain user authority")
				}
				if dst == workRoot(u) {
					stage = published
					return nil
				}
				if scenario.fail == "copy" {
					return errors.New("copy failed")
				}
				stage = "new"
				return nil
			}
			rt.rpc.MMClose = func(string) error { return nil }
			rt.rpc.MMBackup = func(string, string, string, ...string) (string, error) {
				if scenario.fail == "backup" {
					return "", errors.New("scratch failed")
				}
				return "1", nil
			}
			rt.rpc.FilesFlush = func(string, string) (string, error) {
				if scenario.fail == "flush" {
					return "", errors.New("flush failed")
				}
				return stage, nil
			}
			rt.rpc.MFSetCid = func(sid, _, cid string) (string, error) {
				if sid != "session" {
					t.Fatal("commit must retain user authority")
				}
				commitAttempted = true
				if scenario.fail == "commit" {
					return "", errors.New("commit failed")
				}
				published = cid
				if scenario.fail == "reply" {
					return "", errors.New("reply lost")
				}
				return "2", nil
			}
			rt.rpc.MMDelVers = func(string, string, ...string) (any, error) { return nil, nil }
			result, err := rt.uploadComplete("session", u, map[string]string{"upload_id": "handle", "scratch_mid": "scratchabcdefgh", "target_path": "/backup.dat", "size": "3", "expected_content_id": scenario.expected})
			if (err != nil) != scenario.wantError {
				t.Fatalf("error=%v, wantError=%v", err, scenario.wantError)
			}
			if published != scenario.want {
				t.Fatalf("committed=%q, want %q", published, scenario.want)
			}
			if err == nil && str(result["object"].(map[string]any), "content_id") != published {
				t.Fatal("upload response must carry the committed version for the next edit")
			}
			if scenario.expected != "" && stage != published && scenario.size == 3 {
				t.Fatalf("staging=%q differs from committed=%q", stage, published)
			}
		})
	}
}
