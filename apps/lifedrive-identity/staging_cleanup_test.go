package main

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func configureStagingCleanup(t *testing.T, rt *runtime) {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/getvar" || r.URL.Query().Get("name") != "ppt" || r.URL.Query().Get("arg0") != "1" {
			t.Error("unexpected maintenance credential request")
		}
		_, _ = w.Write([]byte("test-local-passport"))
	}))
	t.Cleanup(server.Close)
	rt.cfg.Upstream = server.URL
	rt.rpc.LoginWithPPT = func(token string) (*loginReply, error) {
		if token != "test-local-passport" {
			t.Fatal("unexpected passport")
		}
		return &loginReply{Sid: "node-maintenance"}, nil
	}
	rt.rpc.Logout = func(sid, _ string) error {
		if sid != "node-maintenance" {
			t.Fatal("unexpected logout")
		}
		return nil
	}
}

func TestStagingCleanupBoundary(t *testing.T) {
	u := &user{DriveMID: "driveabcdefgh", State: "active"}
	for _, target := range []string{"/", "/lifedrive-work", "/lifedrive-work/otherabcdefgh/file", workRoot(u) + "/../other", workRoot(u) + "//file", mimeiURL(u.DriveMID, "last", "/")} {
		rt := &runtime{}
		configureStagingCleanup(t, rt)
		rt.rpc.LoginWithPPT = func(string) (*loginReply, error) {
			t.Fatalf("requested maintenance authority for unsafe cleanup %q", target)
			return nil, nil
		}
		if rt.removeUploadStage(u, target, true) == nil {
			t.Fatalf("accepted unsafe cleanup %q", target)
		}
	}
	for _, endpoint := range []string{"http://example.com", "https://127.0.0.1", "http://user@127.0.0.1", "http://127.0.0.1?token=x"} {
		rt := &runtime{cfg: config{Upstream: endpoint}}
		if rt.removeUploadStage(u, workRoot(u), true) == nil {
			t.Fatalf("accepted nonlocal endpoint %q", endpoint)
		}
	}
	for _, failure := range []string{"", "remove", "read"} {
		t.Run(failure, func(t *testing.T) {
			rt := &runtime{}
			configureStagingCleanup(t, rt)
			removed, copied, loggedOut := false, false, false
			// Existence is checked by listing, never FilesStat, which walks a
			// whole directory subtree.
			rt.rpc.FilesLs = func(sid, p string) ([]lsLink, error) {
				if sid != "household" {
					t.Fatal("read used administrator")
				}
				if failure == "read" {
					return nil, errors.New("read denied")
				}
				if p == parentPath(workRoot(u)) {
					return []lsLink{{Name: baseName(workRoot(u)), Type: 1}}, nil
				}
				return nil, nil
			}
			rt.rpc.FilesRm = func(sid, p string, recursive, flush bool) error {
				if sid != "node-maintenance" || p != workRoot(u) || !recursive || flush {
					t.Fatal("unsafe removal")
				}
				removed = true
				if failure == "remove" {
					return errors.New("private-session-detail")
				}
				return nil
			}
			rt.rpc.FilesCopy = func(sid, src, dst string, flush bool) error {
				if sid != "household" || src != mimeiURL(u.DriveMID, "last", "/") || dst != workRoot(u) || flush {
					t.Fatal("unsafe copy")
				}
				copied = true
				return nil
			}
			rt.rpc.Logout = func(sid, _ string) error { loggedOut = sid == "node-maintenance"; return nil }
			err := rt.resetUploadStage("household", u)
			if (err != nil) != (failure != "") || copied != (failure == "") || removed != (failure != "read") || loggedOut != removed {
				t.Fatalf("wrong boundary: error=%v removed=%v copied=%v logout=%v", err, removed, copied, loggedOut)
			}
			if err != nil && strings.Contains(err.Error(), "private-session-detail") {
				t.Fatal("credential detail exposed")
			}
		})
	}
}

func TestStagingCleanupRefusesRedirect(t *testing.T) {
	rt := &runtime{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://example.com/passport", http.StatusFound)
	}))
	defer server.Close()
	rt.cfg.Upstream = server.URL
	if rt.removeUploadStage(&user{DriveMID: "driveabcdefgh", State: "active"}, "/lifedrive-work/driveabcdefgh", true) == nil {
		t.Fatal("followed passport redirect")
	}
}
