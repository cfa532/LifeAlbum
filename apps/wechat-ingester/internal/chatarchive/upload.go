package chatarchive

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"

	"wechat-ingester/internal/lifedrive"
)

// ReadCiphertext reads through the enrolled device's expiring ticket. It never
// needs the archive password or exposes paths outside this account's archive.
func ReadCiphertext(c *lifedrive.Client, app, account, file string) ([]byte, error) {
	if (app != "WeChat" && app != "LINE") || !accountRE.MatchString(account) || !fileRE.MatchString(file) {
		return nil, fmt.Errorf("invalid archive file")
	}
	if err := c.Open(); err != nil {
		return nil, err
	}
	target := path.Join(c.Device.SyncRoot, app, account, file)
	info, err := c.Backup("file_get_info", map[string]string{"path": target}, nil)
	if err != nil {
		return nil, err
	}
	cid, _ := info["content_id"].(string)
	size, _ := info["plaintext_size"].(float64)
	if size < 0 {
		return nil, fmt.Errorf("invalid archive file size")
	}
	// Accepted ingress is durable and readable before background catalog/IPFS
	// publication supplies a CID. Verify those bytes too; never silently omit
	// them from a resumed plan or mistake acceptance for finished publication.
	if cid == "" {
		data := make([]byte, 0, int64(size))
		for int64(len(data)) < int64(size) {
			amount := min(int64(524288), int64(size)-int64(len(data)))
			reply, e := c.Backup("file_read", map[string]string{"path": target, "start": fmt.Sprint(len(data)), "count": fmt.Sprint(amount)}, nil)
			if e != nil {
				return nil, e
			}
			encoded, ok := reply["bytes"].(string)
			if !ok {
				return nil, fmt.Errorf("invalid staged archive read")
			}
			part, e := base64.StdEncoding.DecodeString(encoded)
			if e != nil || int64(len(part)) != amount {
				return nil, fmt.Errorf("incomplete staged archive read")
			}
			data = append(data, part...)
		}
		return data, nil
	}
	ticket, err := c.Backup("file.ticket", map[string]string{"path": target, "content_id": cid}, nil)
	if err != nil {
		return nil, err
	}
	token, _ := ticket["ticket"].(string)
	if token == "" {
		return nil, fmt.Errorf("archive read ticket unavailable")
	}
	response, err := (&http.Client{Timeout: 10 * time.Minute}).Get(strings.TrimRight(c.Device.Endpoint, "/") + "/v1/file?ticket=" + url.QueryEscape(token))
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("archive read returned HTTP %d", response.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, int64(size)+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) != int64(size) {
		return nil, fmt.Errorf("archive read is incomplete")
	}
	return data, nil
}

// UploadResult counts what one Upload did.
type UploadResult struct {
	Uploaded, Unchanged int
}

const chunkSize = 2 << 20 // inside the identity service's 6 MiB request limit after base64

// Plan checks the live catalog as well as remembered plaintext tags. A catalog
// failure must stop planning; it must never be mistaken for an empty backup.
func Plan(c *lifedrive.Client, m *Manifest, tagsPath string) ([]string, error) {
	if err := ValidateManifest(m); err != nil {
		return nil, err
	}
	if err := c.Open(); err != nil {
		return nil, err
	}
	if err := checkDeletions(c, m); err != nil {
		return nil, err
	}
	root := path.Join(c.Device.SyncRoot, m.App, m.Account)
	existing, err := listCIDs(c, root)
	if err != nil {
		return nil, err
	}
	if err = checkArchiveKey(c, m, existing); err != nil {
		return nil, err
	}
	tags := map[string]string{}
	if b, e := os.ReadFile(tagsPath); e == nil {
		_ = json.Unmarshal(b, &tags)
	} else if !os.IsNotExist(e) {
		return nil, e
	}
	var needed []string
	for _, f := range m.Files {
		target := path.Join(root, f.Path)
		_, present := existing[target]
		if !present && tags[target] == f.Tag {
			_, present, err = acceptedObject(c, target)
			if err != nil {
				return nil, err
			}
		}
		if !present || tags[target] != f.Tag {
			needed = append(needed, f.Path)
		}
	}
	return needed, nil
}

// Upload places a received archive (dir, validated by ReadManifest) in the
// device user's backup area at <sync root>/<app>/<account>/. Files whose tag
// matches the last upload recorded in tagsPath are skipped; others replace the
// existing file by its content ID.
func Upload(c *lifedrive.Client, dir string, m *Manifest, tagsPath string) (UploadResult, error) {
	var res UploadResult
	if err := c.Open(); err != nil {
		return res, err
	}
	if err := checkDeletions(c, m); err != nil {
		return res, err
	}
	root := path.Join(c.Device.SyncRoot, m.App, m.Account)
	existing, err := listCIDs(c, root)
	if err != nil {
		return res, err
	}
	if m.KeyFingerprint == "" {
		for _, f := range m.Files {
			if f.Path == "key.json" {
				data, e := os.ReadFile(filepath.Join(dir, "key.json"))
				if e != nil {
					return res, e
				}
				sum := sha256.Sum256(data)
				m.KeyFingerprint = hex.EncodeToString(sum[:])
				break
			}
		}
	}
	if err = checkArchiveKey(c, m, existing); err != nil {
		return res, err
	}
	tags := map[string]string{}
	if b, err := os.ReadFile(tagsPath); err == nil {
		_ = json.Unmarshal(b, &tags)
	}
	// Every pack is present before any month/catalog that references it. The
	// conversation index is published last, including when a delta omits packs.
	var files []File
	for _, f := range m.Files {
		if strings.HasPrefix(f.Path, "media/") {
			files = append(files, f)
		}
	}
	for _, f := range m.Files {
		if !strings.HasPrefix(f.Path, "media/") && f.Path != "index.json.enc" {
			files = append(files, f)
		}
	}
	for _, f := range m.Files {
		if f.Path == "index.json.enc" {
			files = append(files, f)
		}
	}
	type sent struct{ target, tag, id string }
	var uploaded []sent
	for _, f := range files {
		target := path.Join(root, f.Path)
		_, present := existing[target]
		if !present && tags[target] == f.Tag {
			_, present, err = acceptedObject(c, target)
			if err != nil {
				return res, err
			}
		}
		if present && tags[target] == f.Tag {
			res.Unchanged++
			continue
		}
		// The listing shows the committed row even while a newer version waits
		// to commit. Replacing against it would queue a second replacement of
		// the same version, and only the first of those can ever commit.
		expected, err := committedVersion(c, target)
		if err != nil {
			return res, err
		}
		data, err := os.ReadFile(filepath.Join(dir, filepath.FromSlash(f.Path)))
		if err != nil {
			return res, err
		}
		id, err := uploadFile(c, target, data, expected)
		if err != nil {
			return res, fmt.Errorf("upload %s: %w", f.Path, err)
		}
		uploaded = append(uploaded, sent{target, f.Tag, id})
		res.Uploaded++
	}
	if res.Uploaded > 0 {
		// Publish the backup catalog now rather than when writes pause.
		if _, err := c.Backup("backups.commit", nil, nil); err != nil {
			return res, err
		}
	}
	// The node accepts an upload before it commits it, and commits a
	// replacement only if the catalog still holds the version it replaces.
	// Returning before the commit let the next run replace the same file
	// against the old version: the node rejected it as a conflict, silently,
	// and the index stayed days old on every phone. A file counts as stored,
	// and its tag is recorded, only once the node reports this upload committed.
	for _, u := range uploaded {
		if err := waitCommitted(c, u.target, u.id); err != nil {
			return res, err
		}
		tags[u.target] = u.tag
		if err := saveTags(tagsPath, tags); err != nil {
			return res, err
		}
	}
	return res, nil
}

// committedVersion waits for any accepted version of target to settle, then
// returns the catalog's content ID for it, or "" when the catalog has no such
// file. It polls a read because upload_complete is a journaled write.
//
// The wait between reads doubles from 1 s to 30 s. Each read takes the node's
// identity lock, and a commit on a busy disk can take minutes, so reading every
// second kept the node occupied and phone requests expired while they queued.
func committedVersion(c *lifedrive.Client, target string) (string, error) {
	deadline := time.Now().Add(15 * time.Minute)
	wait := time.Second
	for {
		row, err := c.Backup("file_get_info", map[string]string{"path": target}, nil)
		if err != nil {
			if strings.HasSuffix(err.Error(), ": lifedrive.file.not_found") {
				return "", nil
			}
			return "", fmt.Errorf("confirm %s: %w", path.Base(target), err)
		}
		if state, _ := row["storage_state"].(string); state != "staged" {
			cid, _ := row["content_id"].(string)
			return cid, nil
		}
		if time.Now().After(deadline) {
			return "", fmt.Errorf("node has not committed %s after 15 minutes", path.Base(target))
		}
		time.Sleep(wait)
		wait = min(2*wait, 30*time.Second)
	}
}

// waitCommitted returns once upload id is committed. The node answers for the
// upload itself. What the path holds cannot show that: packs are sealed once,
// so a resend after a lost confirmation is the same CID and is not a rejection,
// and a rejected replacement can leave some third version there, which is not
// a success.
func waitCommitted(c *lifedrive.Client, target, id string) error {
	if _, err := committedVersion(c, target); err != nil {
		return err
	}
	done, err := c.Backup("upload_complete", map[string]string{"upload_id": id, "defer_conversion": "1"}, nil)
	if err != nil {
		return fmt.Errorf("confirm %s: %w", path.Base(target), err)
	}
	if state, _ := done["storage_state"].(string); state != "committed" {
		return fmt.Errorf("node reports %s as %q, not committed", path.Base(target), state)
	}
	return nil
}

// Exact-path reads also see durable accepted ingress whose new parent folders
// have not reached the recursively listed catalog yet.
func acceptedObject(c *lifedrive.Client, target string) (string, bool, error) {
	row, err := c.Backup("file_get_info", map[string]string{"path": target}, nil)
	if err != nil {
		if strings.HasSuffix(err.Error(), ": lifedrive.file.not_found") {
			return "", false, nil
		}
		return "", false, err
	}
	if row["path"] != target || row["kind"] == "folder" {
		return "", false, fmt.Errorf("node did not confirm the accepted archive path")
	}
	if row["storage_state"] == "failed" {
		return "", false, fmt.Errorf("node reports a failed attachment save")
	}
	cid, _ := row["content_id"].(string)
	return cid, true, nil
}

func listCIDs(c *lifedrive.Client, root string) (map[string]string, error) {
	var err error
	for attempt := 0; attempt < 4; attempt++ {
		var result map[string]string
		result, err = listCIDsOnce(c, root)
		if err == nil || !strings.Contains(err.Error(), "catalog_cursor_changed") {
			return result, err
		}
		// Background publication can invalidate a paging cursor. Discard the
		// entire partial listing and retry; never combine different revisions.
	}
	return nil, err
}

func listCIDsOnce(c *lifedrive.Client, root string) (map[string]string, error) {
	out := map[string]string{}
	cursor := ""
	for {
		res, err := c.Backup("drive_list", map[string]string{"path": root, "cursor": cursor, "limit": "10000"}, nil)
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

// uploadFile hands data to the node and returns the upload's ID, which later
// asks the node what became of it.
func uploadFile(c *lifedrive.Client, target string, data []byte, expected string) (string, error) {
	token := make([]byte, 16)
	if _, err := rand.Read(token); err != nil {
		return "", err
	}
	size := fmt.Sprint(len(data))
	begun, err := c.Backup("upload_begin", map[string]string{"parent_path": path.Dir(target), "name": path.Base(target),
		"size": size, "upload_token": hex.EncodeToString(token), "expected_content_id": expected, "node_staging": "1", "chat_revision": fmt.Sprint(c.ChatRevision)}, nil)
	if err != nil {
		return "", err
	}
	id, _ := begun["upload_id"].(string)
	if id == "" {
		return "", fmt.Errorf("upload_begin returned no upload_id")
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
			return "", err
		}
		next, _ := written["next_offset"].(float64)
		if int(next) <= offset {
			return "", fmt.Errorf("upload_write did not advance (offset %d)", offset)
		}
		offset = int(next)
		if offset == len(data) {
			if state, _ := written["storage_state"].(string); state == "staged" || state == "committed" {
				return id, nil
			}
		}
	}
	for {
		done, err := c.Backup("upload_complete", map[string]string{"upload_id": id, "scratch_mid": str(begun["scratch_mid"]),
			"target_path": str(begun["target_path"]), "size": size, "mime_type": "application/octet-stream", "kind": "file",
			"expected_content_id": expected, "defer_finalize": "1", "defer_conversion": "1"}, nil)
		if err != nil {
			return "", err
		}
		if done["state"] != "finalizing" {
			return id, nil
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
