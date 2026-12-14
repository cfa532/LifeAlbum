package main

import (
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
)

// Do not move network bytes through the browser. Each step reads one bounded
// SMB range straight into private, durable ingress. The catalog worker imports
// the accepted original with IpfsAdd and attaches its CID to Files, exactly as
// for an ordinary upload. Only committed catalog results count as complete.
// Caller holds s.mu; networkOperation releases it for SMB I/O.
func (s *service) networkImport(u *user, d *device, r request) (any, error) {
	v := r.Values
	generation := u.ContentGeneration
	if r.Op == "network.import" {
		n := s.state.NetworkDrives[v["id"]]
		if n == nil || n.UserID != u.ID {
			return nil, errors.New("Network drive not found.")
		}
		connection := networkImportConnection(*n)
		if _, err := networkPath(v["path"]); err != nil || v["path"] == "" || v["path"] == "/" {
			return nil, errors.New("invalid network source")
		}
		size := parseInt64(v["size"], -1)
		if size < 0 || !strings.HasPrefix(v["version"], fmt.Sprint(size)+":") {
			return nil, errors.New("invalid network source version")
		}
		if err := s.ensureCatalog(u); err != nil {
			return nil, err
		}
		begin, err := s.stagedUpload(u, d, "files", request{Op: "upload_begin", Values: map[string]string{
			"name": v["name"], "size": v["size"], "parent_path": v["destination_parent"],
			"upload_token": "network:" + v["operation_id"],
		}})
		if err != nil {
			return nil, err
		}
		result, ok := begin.(map[string]any)
		if !ok {
			return nil, errors.New("network import could not be prepared")
		}
		id := str(result, "upload_id")
		a, ok := s.uploads[id]
		if !ok || a.ContentGeneration != generation || generation != u.ContentGeneration {
			return nil, errors.New("content_generation_changed")
		}
		if a.NetworkDriveID != "" && (a.NetworkDriveID != v["id"] || a.NetworkSourcePath != v["path"] || a.NetworkSourceVersion != v["version"] || a.NetworkConnection != connection) {
			return nil, errors.New("network import source changed")
		}
		a.NetworkDriveID, a.NetworkSourcePath = v["id"], v["path"]
		a.NetworkSourceVersion, a.NetworkConnection = v["version"], connection
		s.uploads[id] = a
		if err := s.saveUploads(); err != nil {
			return nil, err
		}
		return map[string]any{"upload_id": id, "next_offset": a.Offset, "storage_state": "receiving"}, nil
	}

	id := v["upload_id"]
	a, ok := s.uploads[id]
	if !ok {
		// A verified catalog backup may already have retired the ingress file.
		return s.catalogUploadReceipt(u, d.ID, id)
	}
	if !a.Local || a.NetworkDriveID == "" || a.UserID != u.ID || a.DeviceID != d.ID || a.Area != "files" || a.ContentGeneration != generation {
		return nil, errors.New("network import expired or belongs to another device")
	}
	if a.Failed != "" {
		return nil, errors.New(a.Failed)
	}
	if a.Accepted {
		s.wakeCommits()
		result := stagedCompletionReply(id, a)
		result["next_offset"] = a.Offset
		return result, nil
	}
	if a.Expires < now() {
		return nil, errors.New("network import expired")
	}
	n := s.state.NetworkDrives[a.NetworkDriveID]
	if n == nil || n.UserID != u.ID || networkImportConnection(*n) != a.NetworkConnection {
		return nil, errors.New("Network drive was disconnected.")
	}
	if s.uploadBusy == nil {
		s.uploadBusy = map[string]bool{}
	}
	if s.uploadBusy[id] {
		return nil, errors.New("network import is already reading")
	}
	s.uploadBusy[id] = true
	defer delete(s.uploadBusy, id)
	count := min(int64(maxNetworkRead), a.Size-a.Offset)
	// A zero-byte file still needs a version-pinned stat/read before acceptance.
	read, err := s.networkOperation(u, d, request{Op: "network.read", Values: map[string]string{
		"id": a.NetworkDriveID, "path": a.NetworkSourcePath, "version": a.NetworkSourceVersion,
		"offset": fmt.Sprint(a.Offset), "count": fmt.Sprint(max(1, count)),
	}})
	if err != nil {
		return nil, err
	}
	if s.fatal || u.ContentGeneration != generation || u.State != "active" || !active(d) {
		return nil, errors.New("network import authorization changed")
	}
	latest, exists := s.uploads[id]
	if !exists || latest.Offset != a.Offset || latest.Accepted {
		return nil, errors.New("network import progress changed")
	}
	result, ok := read.(map[string]any)
	if !ok || number(result["size"]) != a.Size {
		return nil, errors.New("network source size changed")
	}
	bytes, err := base64.StdEncoding.DecodeString(str(result, "data"))
	if err != nil || int64(len(bytes)) != count {
		return nil, errors.New("network source read was incomplete")
	}
	if len(bytes) > 0 {
		// The chunk write marks the upload busy itself while it runs outside
		// s.mu; hand the mark over (both under s.mu, so it is never unheld).
		delete(s.uploadBusy, id)
		if _, err = s.stagedUpload(u, d, "files", request{Op: "upload_write", Values: map[string]string{
			"upload_id": id, "offset": fmt.Sprint(a.Offset),
		}, Chunk: bytes}); err != nil {
			return nil, err
		}
	}
	a = s.uploads[id]
	if a.Offset == a.Size {
		if err := s.acceptStagedUpload(id, &a, nil); err != nil {
			return nil, err
		}
		s.uploads[id] = a
		if err := s.saveUploads(); err != nil {
			return nil, err
		}
		s.wakeCommits()
	}
	state := "receiving"
	if a.Accepted {
		state = "staged"
	}
	return map[string]any{"upload_id": id, "next_offset": a.Offset, "storage_state": state}, nil
}

func networkImportConnection(n networkDrive) string {
	// Persist only a fingerprint, never a second copy of the credential.
	return digest(fmt.Sprintf("%#v", n))
}
