package main

import (
	"os"
	"path/filepath"
	"testing"
)

// A device's later committed version retires its own earlier failures, journal
// entry and staged bytes. Anything that version does not replace stays: another
// device's failure, another file, and a failure newer than the commit.
func TestCommitRetiresOnlySupersededFailures(t *testing.T) {
	rt := &runtime{cfg: config{StateDir: t.TempDir()}}
	if err := os.MkdirAll(filepath.Join(rt.cfg.StateDir, "incoming"), 0700); err != nil {
		t.Fatal(err)
	}
	committed := upload{Local: true, UserID: "user", DeviceID: "device", Area: "backups", Target: "/a", AcceptedAt: 100, Complete: true}
	failed := func(change func(*upload)) upload {
		a := committed
		a.Complete, a.Failed, a.AcceptedAt = false, "upload conflict", 50
		if change != nil {
			change(&a)
		}
		return a
	}
	uploads := map[string]upload{
		"committed":     committed,
		"superseded":    failed(nil),
		"other-device":  failed(func(a *upload) { a.DeviceID = "phone" }),
		"other-file":    failed(func(a *upload) { a.Target = "/b" }),
		"newer-failure": failed(func(a *upload) { a.AcceptedAt = 200 }),
	}
	for id := range uploads {
		if err := os.WriteFile(rt.stagedPath(id), []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	s := &service{uploads: uploads, runtime: rt}
	s.retireSupersededFailures(committed)
	for id := range map[string]bool{"committed": true, "superseded": true, "other-device": true, "other-file": true, "newer-failure": true} {
		_, journaled := s.uploads[id]
		_, statErr := os.Stat(rt.stagedPath(id))
		retired := id == "superseded"
		if journaled == retired || (statErr == nil) == retired {
			t.Fatalf("%s: journaled %v, stat error %v", id, journaled, statErr)
		}
	}
}
