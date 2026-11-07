package main

import (
	"encoding/json"
	"errors"
	"path"
	"strconv"
	"strings"
	"time"
)

// A live share never publishes SMB data or credentials. Binding includes the
// connection incarnation, so replacing a connection cannot resurrect old links.
func networkShareBinding(n *networkDrive) string {
	value, _ := json.Marshal([]any{n.ID, n.UserID, n.Host, n.Share, n.Username, n.Domain, n.Secret, n.Guest, n.AddedAt})
	return digest(string(value))
}
func (s *service) networkShareConnected(r *managedShare) bool {
	n := s.state.NetworkDrives[r.NetworkDrive]
	return n != nil && n.UserID == r.UserID && networkShareBinding(n) == r.NetworkBinding
}

// Caller holds s.mu; SMB work releases it. All authority is checked again after I/O.
func (s *service) createNetworkShare(u *user, d *device, v map[string]string) (map[string]any, error) {
	token := v["token"]
	// Shared network content is downloaded through the node's tus-server.
	if s.tusPort.Load() == 0 {
		return nil, errors.New("lifedrive.share.unavailable")
	}
	if !shareToken(token) {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	if s.state.Shares[token] != nil {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	n := s.state.NetworkDrives[v["id"]]
	if n == nil || n.UserID != u.ID {
		return nil, errors.New("Network drive not found.")
	}
	root := v["path"]
	if root == "" {
		root = "/"
	}
	if _, err := networkPath(root); err != nil {
		return nil, errors.New("lifedrive.share.invalid_path")
	}
	if !oneOf(v["kind"], "file", "folder") {
		return nil, errors.New("lifedrive.share.invalid_kind")
	}
	expiry, err := time.Parse(time.RFC3339, v["expires_at"])
	if err != nil || !expiry.After(time.Now()) {
		return nil, errors.New("lifedrive.share.invalid_expiry")
	}
	limit, err := strconv.Atoi(v["max_viewers"])
	if err != nil || limit < 1 || limit > 10000 {
		return nil, errors.New("lifedrive.share.invalid_limit")
	}
	password := v["password_hash"]
	if password != "" && !shareDigest(password) {
		return nil, errors.New("lifedrive.share.invalid_password")
	}
	count := 0
	for _, r := range s.state.Shares {
		if r.UserID == u.ID {
			count++
		}
	}
	if count >= 500 {
		return nil, errors.New("lifedrive.share.too_many")
	}
	binding := networkShareBinding(n)
	result, err := s.networkOperation(u, d, request{Op: "network.stat", Values: map[string]string{"id": n.ID, "path": root}})
	if err != nil {
		return nil, err
	}
	current := s.state.NetworkDrives[v["id"]]
	if current == nil || networkShareBinding(current) != binding {
		return nil, errors.New("Network drive was disconnected.")
	}
	info, ok := result.(map[string]any)
	if !ok || info["folder"] != (v["kind"] == "folder") {
		return nil, errors.New("lifedrive.share.invalid_kind")
	}
	// Another creation can complete while the stat releases the lock.
	count = 0
	for _, r := range s.state.Shares {
		if r.UserID == u.ID {
			count++
		}
	}
	if s.state.Shares[token] != nil || count >= 500 || !expiry.After(time.Now()) {
		return nil, errors.New("lifedrive.share.create_failed")
	}
	r := &managedShare{Token: token, UserID: u.ID, Area: "files", Path: root, Kind: v["kind"], NetworkDrive: current.ID, NetworkBinding: binding, CreatedAt: time.Now().UTC().Format(time.RFC3339), ExpiresAt: expiry.UTC().Format(time.RFC3339), MaxViewers: limit, PasswordHash: password, Viewers: map[string]bool{}}
	if s.state.Shares == nil {
		s.state.Shares = map[string]*managedShare{}
	}
	s.state.Shares[token] = r
	if err := s.save(); err != nil {
		delete(s.state.Shares, token)
		return nil, err
	}
	view := r.view()
	view["network_name"] = current.Name
	return map[string]any{"share": view}, nil
}

// Only paths relative to the selected root are accepted, never a drive ID,
// host or credential from the visitor. Every component is checked before SMB.
func networkSharePath(r *managedShare, relative string) (string, error) {
	if relative == "" {
		relative = "/"
	}
	if _, err := networkPath(relative); err != nil {
		return "", errors.New("lifedrive.share.invalid_path")
	}
	if r.Kind == "file" && relative != "/" {
		return "", errors.New("lifedrive.share.invalid_path")
	}
	full := path.Join(r.Path, strings.TrimPrefix(relative, "/"))
	if _, err := networkPath(full); err != nil {
		return "", errors.New("lifedrive.share.invalid_path")
	}
	return full, nil
}

func (s *service) networkShare(packet string) map[string]any {
	var v map[string]string
	if len(packet) > 16384 || json.Unmarshal([]byte(packet), &v) != nil {
		return map[string]any{"share_error": "lifedrive.share.invalid_path"}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	result, err := s.networkShareLocked(v)
	if err != nil {
		return map[string]any{"share_error": err.Error()}
	}
	return result
}
func (s *service) networkShareLocked(v map[string]string) (map[string]any, error) {
	if !oneOf(v["op"], "stat", "browse", "read", "download", "snapshot_browse", "preview", "previews") {
		return nil, errors.New("lifedrive.share.invalid_path")
	}
	if _, err := s.openManagedShare(v["token"], v["viewer"], v["password_hash"]); err != nil {
		return nil, err
	}
	r := s.state.Shares[v["token"]]
	if v["op"] == "snapshot_browse" {
		return s.browseSnapshotShare(v, r)
	}
	if r.NetworkDrive == "" {
		if v["op"] == "preview" || v["op"] == "previews" {
			return s.snapshotSharePreviews(v, r)
		}
		return nil, errors.New("lifedrive.share.not_found")
	}
	full, err := networkSharePath(r, v["path"])
	if err != nil {
		return nil, err
	}
	if r.Kind == "file" && v["op"] == "browse" {
		return nil, errors.New("lifedrive.share.invalid_path")
	}
	n := s.state.NetworkDrives[r.NetworkDrive]
	connection := *n
	password := ""
	if !n.Guest {
		password, err = s.networkPassword(n, nil)
		if err != nil {
			return nil, errors.New("lifedrive.share.unavailable")
		}
	}
	if s.networkBusy >= 8 || s.networkShareBusy >= 4 {
		return nil, errors.New("lifedrive.share.busy")
	}
	remote, _ := networkPath(full)
	fields := map[string]string{"path": full, "offset": v["offset"], "count": v["count"], "version": v["version"]}
	var previewItems []thumbnailRequest
	if v["op"] == "previews" {
		previewItems, err = parseThumbnailRequests(v["items"])
		if err != nil {
			return nil, errors.New("lifedrive.share.invalid_path")
		}
		resolved := make([]thumbnailRequest, len(previewItems))
		for i, item := range previewItems {
			fullPath, err := networkSharePath(r, item.Path)
			if err != nil {
				return nil, err
			}
			resolved[i] = thumbnailRequest{Path: fullPath, Version: item.Version}
		}
		encoded, _ := json.Marshal(resolved)
		fields["items"] = string(encoded)
	}
	// Access and every visitor-relative path were checked above. Reply from the
	// cache/queue without holding the application invocation through SMB decoding.
	if v["op"] == "preview" {
		return s.networkPreview(connection, password, "viewer\x00"+v["viewer"], full, v["version"]), nil
	}
	if v["op"] == "previews" {
		answer, err := s.networkPreviews(connection, password, "viewer\x00"+v["viewer"], fields)
		if err != nil {
			return nil, err
		}
		for i, row := range answer["thumbnails"].([]map[string]any) {
			row["path"] = previewItems[i].Path
		}
		return answer, nil
	}
	s.networkBusy++
	s.networkShareBusy++
	s.mu.Unlock()
	operation := v["op"]
	if operation == "download" {
		operation = "stat"
	}
	result, readErr := s.networkSMB(connection, password, "network."+operation, remote, fields)
	s.mu.Lock()
	s.networkBusy--
	s.networkShareBusy--
	// Revocation, expiry, owner disable and connection removal during SMB work
	// must discard the result, including bytes already read into memory.
	if _, err = s.openManagedShare(v["token"], v["viewer"], v["password_hash"]); err != nil {
		return nil, err
	}
	if readErr != nil {
		if strings.Contains(readErr.Error(), "file changed") {
			return nil, errors.New("lifedrive.share.changed")
		}
		return nil, errors.New("lifedrive.share.unavailable")
	}
	answer, ok := result.(map[string]any)
	if !ok {
		return nil, errors.New("lifedrive.share.unavailable")
	}
	if v["op"] == "download" {
		if version := v["version"]; version != "" && answer["version"] != version {
			return nil, errors.New("lifedrive.share.changed")
		}
		return s.issueNetworkDownload(v, answer)
	}
	if rows, ok := answer["thumbnails"].([]map[string]any); ok {
		for i, row := range rows {
			// Return only the visitor's relative path, never the private NAS root.
			row["path"] = previewItems[i].Path
		}
	}
	if rows, ok := answer["entries"].([]map[string]any); ok {
		for _, row := range rows {
			// Do not disclose the NAS path above the selected folder.
			name, _ := row["name"].(string)
			row["path"] = path.Join("/", v["path"], name)
		}
	}
	return answer, nil
}

// Public listings are rooted in the isolated published snapshot, never the drive.
// Called with s.mu held and revalidated after node I/O.
func (s *service) browseSnapshotShare(v map[string]string, r *managedShare) (map[string]any, error) {
	if r.NetworkDrive != "" || r.Kind != "folder" || r.MID == "" {
		return nil, errors.New("lifedrive.share.invalid_path")
	}
	relative, err := normalizeDirectory(v["path"])
	if err != nil {
		return nil, errors.New("lifedrive.share.invalid_path")
	}
	locator := mimeiURL(r.MID, "last", path.Join("/"+baseName(r.Path), relative))
	s.mu.Unlock()
	links, listErr := s.runtime.rpc.FilesLs("", locator)
	s.mu.Lock()
	if _, err = s.openManagedShare(v["token"], v["viewer"], v["password_hash"]); err != nil {
		return nil, err
	}
	if listErr != nil {
		return nil, errors.New("lifedrive.share.unavailable")
	}
	entries := []map[string]any{}
	for _, link := range links {
		if link.Name == "" || link.Name == "." || link.Name == ".." || strings.ContainsAny(link.Name, "/\\") {
			continue
		}
		entries = append(entries, map[string]any{"name": link.Name, "path": path.Join(relative, link.Name), "folder": link.Type == 1 || link.Type == 5, "size": link.Size})
	}
	return map[string]any{"entries": entries}, nil
}
