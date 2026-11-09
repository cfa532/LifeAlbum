package main

import (
	"errors"
	"path"
	"strings"
)

// Caller holds s.mu. Resolve only inside this share's immutable snapshot, never
// from a CID or private catalog path supplied by the visitor. The same engine
// and owner-scoped cache serve personal files and managed shares, including RAW.
func (s *service) snapshotSharePreviews(v map[string]string, r *managedShare) (map[string]any, error) {
	if !oneOf(r.Kind, "file", "folder") || !validSharedCID(r.CID) {
		return nil, errors.New("lifedrive.share.invalid_path")
	}
	items := []thumbnailRequest{{Path: v["path"], Version: v["version"]}}
	if v["op"] == "previews" {
		var err error
		items, err = parseThumbnailRequests(v["items"])
		if err != nil {
			return nil, errors.New("lifedrive.share.invalid_path")
		}
	}
	locators := make([]string, len(items))
	for i, item := range items {
		parts, err := splitCleanPath(item.Path)
		if err != nil || !strings.HasPrefix(item.Path, "/") || (r.Kind == "file" && item.Path != "/") || (r.Kind == "folder" && len(parts) == 0) {
			return nil, errors.New("lifedrive.share.invalid_path")
		}
		locators[i] = "ipfs/" + r.CID
		if len(parts) > 0 {
			locators[i] += "/" + strings.Join(parts, "/")
		}
	}
	owner := &user{ID: r.UserID}
	name := baseName(r.Path)
	if s.networkShareBusy >= 4 {
		return nil, errors.New("lifedrive.share.busy")
	}
	s.networkShareBusy++
	s.mu.Unlock()
	rows := make([]map[string]any, len(items))
	for i, item := range items {
		row := map[string]any{"path": item.Path, "status": "unavailable"}
		rows[i] = row
		stat, err := s.runtime.rpc.FilesStat("", locators[i])
		if err != nil || !validSharedCID(statHash(stat)) {
			continue
		}
		fileName := name
		if item.Path != "/" {
			fileName = path.Base(item.Path)
		}
		if reply, err := s.runtime.videoPoster(owner, "share\x00"+r.Token, fileName, statHash(stat), statSize(stat)); err == nil {
			for key, value := range reply {
				row[key] = value
			}
		}
	}
	s.mu.Lock()
	s.networkShareBusy--
	// Discard every result if the link expired, was revoked, or its owner was
	// disabled during node I/O. Cache hits pass through this authorization too.
	if _, err := s.openManagedShare(v["token"], v["viewer"], v["password_hash"]); err != nil {
		return nil, err
	}
	if v["op"] == "preview" {
		return rows[0], nil
	}
	return map[string]any{"thumbnails": rows}, nil
}
