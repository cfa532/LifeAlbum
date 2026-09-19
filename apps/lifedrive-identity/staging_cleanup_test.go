package main

import (
	"errors"
	"strings"
	"testing"
)

func TestStagingCleanupBoundary(t *testing.T) {
	u := &user{DriveMID: "driveabcdefgh", State: "active"}
	for _, target := range []string{"/", "/lifedrive-work", "/lifedrive-work/otherabcdefgh/file", workRoot(u) + "/../other", workRoot(u) + "//file", mimeiURL(u.DriveMID, "last", "/")} {
		rt := &runtime{}
		rt.rpc.FilesRm = func(sid, p string, recursive, flush bool) error {
			t.Fatalf("attempted removal of unsafe target %q", target)
			return nil
		}
		if rt.removeUploadStage("household", u, target, true) == nil {
			t.Fatalf("accepted unsafe cleanup %q", target)
		}
	}
	if err := (&runtime{}).removeUploadStage("household", nil, workRoot(u), true); err == nil {
		t.Fatal("accepted missing user")
	}
	if err := (&runtime{}).removeUploadStage("household", &user{DriveMID: "driveabcdefgh"}, workRoot(u), true); err == nil {
		t.Fatal("accepted inactive user")
	}
	for _, failure := range []string{"", "remove"} {
		t.Run(failure, func(t *testing.T) {
			rt := &runtime{}
			removed := false
			// Existence is checked by listing, never FilesStat, which walks a
			// whole directory subtree.
			rt.rpc.FilesLs = func(sid, p string) ([]lsLink, error) {
				if sid != "household" {
					t.Fatal("read used another session")
				}
				if p == parentPath(workRoot(u)) {
					return []lsLink{{Name: baseName(workRoot(u)), Type: 1}}, nil
				}
				return nil, nil
			}
			rt.rpc.FilesRm = func(sid, p string, recursive, flush bool) error {
				if sid != "household" || p != workRoot(u) || !recursive || flush {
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
				return nil
			}
			err := rt.resetUploadStage("household", u)
			if (err != nil) != (failure != "") || removed != (failure != "") {
				t.Fatalf("wrong boundary: error=%v removed=%v", err, removed)
			}
			if err != nil && strings.Contains(err.Error(), "private-session-detail") {
				t.Fatal("credential detail exposed")
			}
		})
	}
}
