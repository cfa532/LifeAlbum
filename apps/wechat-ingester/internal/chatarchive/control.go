package chatarchive

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"path"
	"strings"
	"time"

	"wechat-ingester/internal/lifedrive"
)

// The on/off switch and last-backup status live as two small plaintext files
// in the backup area at a fixed top-level path per chat app
// (docs/LIFEDRIVE_WECHAT_INGESTER.md §8b):
//
//	/<App>/control.json   the phone writes the on/off intent
//	/<App>/status.json    the node writes after each ingest (no password needed)
//
// This path is deliberately not under the archive's `<device>/<App>/<account>/`
// folder: the phone can address it before any backup exists and without knowing
// the ingester's device-folder name or the account hash. A top-level folder
// whose name is a chat app is already hidden from the Synced device list, and
// the archive scan only matches the 5-part key.json / index.json.enc paths, so
// these control files stay out of both.

// Control is the phone-written on/off intent (control.json).
type Control struct {
	Version   int    `json:"version"`
	Backup    bool   `json:"backup"`
	UpdatedAt string `json:"updated_at,omitempty"`
}

// Status is the node-written last-backup record (status.json). It is plaintext
// so a phone shows it before the chat-backup password is entered.
type Status struct {
	Version       int    `json:"version"`
	LastBackup    string `json:"last_backup"`
	Computer      string `json:"computer,omitempty"`
	Account       string `json:"account,omitempty"`
	Conversations int    `json:"conversations"`
	Messages      int    `json:"messages"`
}

// controlPath / statusPath are absolute backup-area paths for one app.
func controlPath(app string) string { return path.Join("/", app, "control.json") }
func statusPath(app string) string  { return path.Join("/", app, "status.json") }

// ReadControl returns the on/off intent for app. found is false when the phone
// has never written control.json (treated as off by the caller).
func ReadControl(c *lifedrive.Client, app string) (ctrl Control, found bool, err error) {
	if err = c.Open(); err != nil {
		return ctrl, false, err
	}
	_, err = c.Backup("file_get_info", map[string]string{"path": controlPath(app)}, nil)
	if err != nil {
		if strings.HasSuffix(err.Error(), ": lifedrive.file.not_found") {
			return ctrl, false, nil
		}
		return ctrl, false, err
	}
	res, err := c.Backup("file_read", map[string]string{"path": controlPath(app), "start": "0", "count": "65536"}, nil)
	if err != nil {
		return ctrl, false, err
	}

	raw, _ := res["bytes"].(string)
	data, err := base64.StdEncoding.DecodeString(raw)
	if err != nil {
		return ctrl, false, fmt.Errorf("chatarchive: control.json is not base64: %w", err)
	}
	var record struct {
		Version   int    `json:"version"`
		Backup    *bool  `json:"backup"`
		UpdatedAt string `json:"updated_at"`
	}
	if err := json.Unmarshal(data, &record); err != nil {
		return ctrl, false, fmt.Errorf("chatarchive: control.json is not JSON: %w", err)
	}
	if record.Version != 1 || record.Backup == nil {
		return ctrl, false, fmt.Errorf("chatarchive: invalid or unsupported control record")
	}
	ctrl = Control{Version: record.Version, Backup: *record.Backup, UpdatedAt: record.UpdatedAt}
	return ctrl, true, nil
}

// WriteStatus replaces status.json for app, so a phone can show the last backup
// time and which computer it came from before entering the password.
func WriteStatus(c *lifedrive.Client, app string, s Status) error {
	if err := c.Open(); err != nil {
		return err
	}
	s.Version = 1
	if s.LastBackup == "" {
		s.LastBackup = time.Now().Format(time.RFC3339)
	}
	data, err := json.Marshal(s)
	if err != nil {
		return err
	}
	target := statusPath(app)
	cid := ""
	if existing, err := listCIDs(c, path.Dir(target)); err == nil {
		cid = existing[target]
	}
	if err := uploadFile(c, target, data, cid); err != nil {
		return err
	}
	_, err = c.Backup("backups.commit", nil, nil)
	return err
}
