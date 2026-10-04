package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestShareStagingAuthorityBoundary(t *testing.T) {
	dir := t.TempDir()
	binary := filepath.Join(dir, "node-files")
	if err := os.WriteFile(binary, []byte("#!/bin/sh\nprintf '%s\\n' \"$@\" >> commands\n"), 0700); err != nil {
		t.Fatal(err)
	}
	rt := &runtime{cfg: config{LeitherRoot: dir, LeitherBinary: binary}}
	rt.rpc.FilesLs = func(sid, path string) ([]lsLink, error) {
		if sid != "household" {
			t.Fatal("lookup changed household authority")
		}
		return nil, nil
	}
	rt.rpc.FilesMkdir = func(string, string, bool) error {
		t.Fatal("share creation used a household session for an administrator-only mutation")
		return nil
	}
	for _, path := range []string{"/", "/lifedrive-shares", "/private/user/file", "/lifedrive-shares/../private", "/lifedrive-shares//token", "/lifedrive-shares/token/../file", "/lifedrive-shares/token\\file"} {
		if err := rt.ensureShareDirectory("household", path); err == nil {
			t.Fatalf("accepted %q", path)
		}
		if err := rt.copyShareContent("QmYwAPJzv5CZsnAzt8auVZRnGiVZUBdkTyrp7uMRFJG5sc", path); err == nil {
			t.Fatalf("accepted copy to %q", path)
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "commands")); !os.IsNotExist(err) {
		t.Fatal("unsafe request reached node authority")
	}
	if err := rt.ensureShareDirectory("household", "/lifedrive-shares/generated-token"); err != nil {
		t.Fatal(err)
	}
	commands, err := os.ReadFile(filepath.Join(dir, "commands"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(commands), "/lifedrive-shares/generated-token\n") {
		t.Fatal("isolated share directory was not created")
	}
}
