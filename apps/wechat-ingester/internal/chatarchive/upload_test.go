package chatarchive

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"wechat-ingester/internal/lifedrive"
)

// An unavailable catalog must never turn existing archives into new uploads
// without their expected content IDs.
func TestUploadStopsOnUnreadableCatalog(t *testing.T) {
	var uploads int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var request struct {
			Op string `json:"op"`
		}
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			t.Error(err)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		switch request.Op {
		case "content.state":
			fmt.Fprint(w, `{"success":true,"data":{"generation":"0"}}`)
		case "drive_list":
			fmt.Fprint(w, `{"success":false,"error":{"code":"catalog object has no parent"}}`)
		default:
			uploads++
			fmt.Fprint(w, `{"success":false,"error":{"code":"unexpected write"}}`)
		}
	}))
	defer server.Close()
	client := lifedrive.NewClient(&lifedrive.Device{Endpoint: server.URL, NodeID: "fixture-node", SyncRoot: "/Computer", Seed: base64.RawURLEncoding.EncodeToString(make([]byte, 32))})
	_, err := Upload(client, t.TempDir(), &Manifest{App: "WeChat", Account: "account", Files: []File{{Path: "index.json.enc", Tag: "new"}}}, "")
	if err == nil || !strings.Contains(err.Error(), "catalog object has no parent") {
		t.Fatalf("wanted original catalog error, got %v", err)
	}
	if uploads != 0 {
		t.Fatalf("attempted %d operations after catalog read failed", uploads)
	}
}

// uploadFixture runs one Upload of a single pack against a fake node. get
// answers each file_get_info, and complete answers the confirming upload_complete.
// It returns Upload's error, the expectation sent with upload_begin, and whether
// the pack's tag was recorded.
func uploadFixture(t *testing.T, get func(call int) string, complete string) (error, string, bool) {
	t.Helper()
	const name = "media/" + "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" + ".bin.enc"
	account := "0123456789abcdef"
	target := "/Computer/WeChat/" + account + "/" + name
	gets := 0
	expected := ""
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var request struct {
			Op     string            `json:"op"`
			Values map[string]string `json:"values"`
		}
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			t.Error(err)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		switch request.Op {
		case "content.state":
			fmt.Fprint(w, `{"success":true,"data":{"generation":"0"}}`)
		case "drive_list":
			fmt.Fprintf(w, `{"success":true,"data":{"objects":[{"path":%q,"content_id":"listed","kind":"file"}]}}`, target)
		case "file_get_info":
			gets++
			fmt.Fprint(w, get(gets))
		case "upload_begin":
			expected = request.Values["expected_content_id"]
			fmt.Fprint(w, `{"success":true,"data":{"upload_id":"upload-1","next_offset":0}}`)
		case "upload_write":
			fmt.Fprint(w, `{"success":true,"data":{"next_offset":4,"storage_state":"staged"}}`)
		case "upload_complete":
			if request.Values["upload_id"] != "upload-1" {
				t.Errorf("confirmed upload %q", request.Values["upload_id"])
			}
			fmt.Fprint(w, complete)
		default: // chat.deletions, backups.commit
			fmt.Fprint(w, `{"success":true,"data":{}}`)
		}
	}))
	defer server.Close()
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "media"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, filepath.FromSlash(name)), []byte("pack"), 0o600); err != nil {
		t.Fatal(err)
	}
	tagsPath := filepath.Join(t.TempDir(), "tags.json")
	client := lifedrive.NewClient(&lifedrive.Device{Endpoint: server.URL, NodeID: "fixture-node", SyncRoot: "/Computer", Seed: base64.RawURLEncoding.EncodeToString(make([]byte, 32))})
	_, err := Upload(client, dir, &Manifest{App: "WeChat", Account: account, Files: []File{{Path: name, Tag: "new"}}}, tagsPath)
	tags := map[string]string{}
	if b, readErr := os.ReadFile(tagsPath); readErr == nil {
		if readErr = json.Unmarshal(b, &tags); readErr != nil {
			t.Fatal(readErr)
		}
	}
	return err, expected, tags[target] == "new"
}

func committedRow(cid string) string {
	return fmt.Sprintf(`{"success":true,"data":{"storage_state":"committed","content_id":%q}}`, cid)
}

const uploadCommitted = `{"success":true,"data":{"storage_state":"committed"}}`

// Packs are sealed once, so a resend after a lost confirmation has the CID the
// catalog already holds. That is stored, not rejected; treating it as a rejection
// kept the tag unsaved and stopped every later backup at this pack.
func TestUploadAcceptsIdenticalResend(t *testing.T) {
	err, expected, recorded := uploadFixture(t, func(int) string { return committedRow("same") }, uploadCommitted)
	if err != nil {
		t.Fatal(err)
	}
	if expected != "same" || !recorded {
		t.Fatalf("expected %q, tag recorded %v", expected, recorded)
	}
}

// A rejected replacement can leave a third version at the path. The tag must not
// claim this upload's version is stored, or the file is skipped as unchanged.
func TestUploadRejectionKeepsTagUnsaved(t *testing.T) {
	err, _, recorded := uploadFixture(t, func(int) string { return committedRow("third") },
		`{"success":false,"error":{"code":"upload conflict: a different file already uses this name"}}`)
	if err == nil || !strings.Contains(err.Error(), "upload conflict") {
		t.Fatalf("wanted the node's conflict, got %v", err)
	}
	if recorded {
		t.Fatal("recorded the tag of a rejected upload")
	}
}

// A version still waiting to commit is what the replacement must expect, not the
// older row the listing shows; otherwise the two replacements conflict.
func TestUploadWaitsForStagedVersionBeforeReplacing(t *testing.T) {
	err, expected, recorded := uploadFixture(t, func(call int) string {
		if call == 1 {
			return `{"success":true,"data":{"storage_state":"staged"}}`
		}
		return committedRow("newer")
	}, uploadCommitted)
	if err != nil {
		t.Fatal(err)
	}
	if expected != "newer" || !recorded {
		t.Fatalf("expected %q, tag recorded %v", expected, recorded)
	}
}
