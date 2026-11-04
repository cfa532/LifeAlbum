package chatarchive

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"

	"wechat-ingester/internal/lifedrive"
)

// UploadResult counts what one Upload did.
type UploadResult struct {
	Uploaded, Unchanged int
}

const chunkSize = 2 << 20 // inside the identity service's 6 MiB request limit after base64

// Upload places a received archive (dir, validated by ReadManifest) in the
// device user's backup area at <sync root>/<app>/<account>/. Files whose tag
// matches the last upload recorded in tagsPath are skipped; others replace the
// existing file by its content ID.
func Upload(c *lifedrive.Client, dir string, m *Manifest, tagsPath string) (UploadResult, error) {
	var res UploadResult
	if err := c.Open(); err != nil {
		return res, err
	}
	root := path.Join(c.Device.SyncRoot, m.App, m.Account)
	existing, err := listCIDs(c, root)
	if err != nil {
		return res, err
	}
	tags := map[string]string{}
	if b, err := os.ReadFile(tagsPath); err == nil {
		_ = json.Unmarshal(b, &tags)
	}
	// The index goes last: a phone that reads it then finds every month it names.
	files := append([]File{}, m.Files...)
	for i, f := range files {
		if f.Path == "index.json.enc" {
			files = append(append(files[:i:i], files[i+1:]...), f)
			break
		}
	}
	for _, f := range files {
		target := path.Join(root, f.Path)
		cid, present := existing[target]
		if present && tags[target] == f.Tag {
			res.Unchanged++
			continue
		}
		data, err := os.ReadFile(filepath.Join(dir, filepath.FromSlash(f.Path)))
		if err != nil {
			return res, err
		}
		if err := uploadFile(c, target, data, cid); err != nil {
			return res, fmt.Errorf("upload %s: %w", f.Path, err)
		}
		tags[target] = f.Tag
		if err := saveTags(tagsPath, tags); err != nil {
			return res, err
		}
		res.Uploaded++
	}
	if res.Uploaded > 0 {
		// Publish the backup catalog now rather than when writes pause.
		if _, err := c.Backup("backups.commit", nil, nil); err != nil {
			return res, err
		}
	}
	return res, nil
}

func listCIDs(c *lifedrive.Client, root string) (map[string]string, error) {
	out := map[string]string{}
	cursor := ""
	for {
		res, err := c.Backup("drive_list", map[string]string{"path": root, "cursor": cursor}, nil)
		if err != nil {
			// A first backup has no folder yet. Other failures must stop the
			// upload: treating an unreadable catalog as empty loses overwrite guards.
			if len(out) == 0 && cursor == "" && strings.HasSuffix(err.Error(), ": lifedrive.drive.list_failed") {
				return out, nil
			}
			return nil, err
		}
		objects, _ := res["objects"].([]any)
		for _, o := range objects {
			row, _ := o.(map[string]any)
			p, _ := row["path"].(string)
			cid, _ := row["content_id"].(string)
			if p != "" && row["kind"] != "folder" {
				out[p] = cid
			}
		}
		next, _ := res["next_cursor"].(string)
		if next == "" {
			return out, nil
		}
		cursor = next
	}
}

func uploadFile(c *lifedrive.Client, target string, data []byte, expected string) error {
	token := make([]byte, 16)
	if _, err := rand.Read(token); err != nil {
		return err
	}
	size := fmt.Sprint(len(data))
	begun, err := c.Backup("upload_begin", map[string]string{"parent_path": path.Dir(target), "name": path.Base(target),
		"size": size, "upload_token": hex.EncodeToString(token), "expected_content_id": expected, "node_staging": "1"}, nil)
	if err != nil {
		return err
	}
	id, _ := begun["upload_id"].(string)
	if id == "" {
		return fmt.Errorf("upload_begin returned no upload_id")
	}
	offset := 0
	if n, ok := begun["next_offset"].(float64); ok {
		offset = int(n)
	}
	for offset < len(data) {
		end := min(offset+chunkSize, len(data))
		written, err := c.Backup("upload_write", map[string]string{"upload_id": id, "offset": fmt.Sprint(offset),
			"finish_upload": map[bool]string{true: "1", false: "0"}[end == len(data)], "kind": "file", "defer_conversion": "1"}, data[offset:end])
		if err != nil {
			return err
		}
		next, _ := written["next_offset"].(float64)
		if int(next) <= offset {
			return fmt.Errorf("upload_write did not advance (offset %d)", offset)
		}
		offset = int(next)
		if offset == len(data) {
			if state, _ := written["storage_state"].(string); state == "staged" || state == "committed" {
				return nil
			}
		}
	}
	for {
		done, err := c.Backup("upload_complete", map[string]string{"upload_id": id, "scratch_mid": str(begun["scratch_mid"]),
			"target_path": str(begun["target_path"]), "size": size, "mime_type": "application/octet-stream", "kind": "file",
			"expected_content_id": expected, "defer_finalize": "1", "defer_conversion": "1"}, nil)
		if err != nil {
			return err
		}
		if done["state"] != "finalizing" {
			return nil
		}
		time.Sleep(500 * time.Millisecond)
	}
}

func str(v any) string { s, _ := v.(string); return s }

func saveTags(p string, tags map[string]string) error {
	b, err := json.Marshal(tags)
	if err != nil {
		return err
	}
	tmp := p + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, p)
}
