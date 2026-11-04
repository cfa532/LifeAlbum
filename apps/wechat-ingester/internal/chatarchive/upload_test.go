package chatarchive

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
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
