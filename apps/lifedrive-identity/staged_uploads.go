package main

import (
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Private, durable ingress. Acknowledging a file transfers responsibility to
// this node; accepted files never expire merely because IPFS is unavailable.
// Only opaque server-generated IDs address disk files, never client paths.
func (rt *runtime) stagedPath(id string) string {
	return filepath.Join(rt.cfg.StateDir, "incoming", digest(id))
}

func (s *service) saveUploads() error {
	if err := atomicJSON(filepath.Join(s.cfg.StateDir, "uploads.json"), s.uploads); err != nil {
		s.fatal = true
		return errors.New("upload recovery storage unavailable")
	}
	return nil
}

func (s *service) activeUploadCount() int {
	count := 0
	for _, a := range s.uploads {
		if !a.Complete && !(a.Local && a.Accepted) {
			count++
		}
	}
	return count
}

// Called with s.mu held, after authentication. No Leither calls occur here.
func (s *service) stagedUpload(u *user, d *device, area string, r request) (any, error) {
	id := r.Values["upload_id"]
	s.lastIngress = time.Now()
	if r.Op == "upload_begin" {
		name := cleanName(r.Values["name"])
		size := parseInt64(r.Values["size"], -1)
		parent, err := normalizeDirectory(r.Values["parent_path"])
		if err != nil || name == "" || size < 0 {
			return nil, errors.New("invalid upload")
		}
		target := joinPath(parent, name)
		// A lost acceptance reply must not enqueue the same backup twice.
		for existingID, a := range s.uploads {
			if a.Local && !a.Complete && a.UserID == u.ID && a.DeviceID == d.ID && a.Area == area && a.Target == target && a.Size == size && (a.Accepted || a.Expires >= now()) {
				return stagedBeginReply(existingID, a), nil
			}
		}
		queued := 0
		for _, a := range s.uploads {
			if a.Local && a.Accepted && !a.Complete {
				queued++
			}
		}
		if s.activeUploadCount()+s.uploadAdmissions >= 64 || queued >= maxItems {
			return nil, errors.New("upload queue is full")
		}
		id = randomID()
		path := s.runtime.stagedPath(id)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			return nil, err
		}
		f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			return nil, err
		}
		err = f.Sync()
		closeErr := f.Close()
		if err == nil {
			err = closeErr
		}
		if err != nil {
			_ = os.Remove(path)
			return nil, err
		}
		// Sync the directory before persisting a receipt that names this file.
		dir, err := os.Open(filepath.Dir(path))
		if err != nil {
			return nil, err
		}
		err = dir.Sync()
		_ = dir.Close()
		if err != nil {
			return nil, err
		}
		a := upload{UserID: u.ID, DeviceID: d.ID, Area: area, Target: target, Size: size, Local: true, Expires: now() + uploadIdleSeconds(area)}
		s.uploads[id] = a
		if err := s.saveUploads(); err != nil {
			return nil, err
		}
		return stagedBeginReply(id, a), nil
	}
	a, ok := s.uploads[id]
	if !ok || !a.Local || a.UserID != u.ID || a.DeviceID != d.ID || a.Area != area || (!a.Accepted && a.Expires < now()) {
		return nil, errors.New("upload expired or belongs to another device")
	}
	switch r.Op {
	case "upload_write":
		offset := parseInt64(r.Values["offset"], -1)
		if a.Accepted || offset != a.Offset || len(r.Chunk) == 0 || len(r.Chunk) > uploadMaxChunkSize || int64(len(r.Chunk)) > a.Size-a.Offset {
			return nil, errors.New("invalid upload offset or size")
		}
		f, err := os.OpenFile(s.runtime.stagedPath(id), os.O_WRONLY, 0600)
		if err != nil {
			return nil, err
		}
		n, err := f.WriteAt(r.Chunk, offset)
		if err == nil && n != len(r.Chunk) {
			err = io.ErrShortWrite
		}
		if err == nil {
			err = f.Sync()
		}
		closeErr := f.Close()
		if err == nil {
			err = closeErr
		}
		if err != nil {
			return nil, err
		}
		a.Offset += int64(n)
		a.Expires = now() + uploadIdleSeconds(area)
		// The final durable chunk can also accept the file, saving a separate
		// completion request during the phone's limited execution window.
		if r.Values["finish_upload"] == "1" && a.Offset == a.Size {
			if err := s.acceptStagedUpload(id, &a, r.Values); err != nil {
				return nil, err
			}
		}
		s.uploads[id] = a
		if err := s.saveUploads(); err != nil {
			return nil, err
		}
		result := map[string]any{"upload_id": id, "next_offset": a.Offset, "received": n, "storage_area": area}
		if a.Accepted {
			for key, value := range stagedCompletionReply(id, a) {
				result[key] = value
			}
		}
		return result, nil
	case "upload_complete":
		if !a.Accepted {
			if err := s.acceptStagedUpload(id, &a, r.Values); err != nil {
				return nil, err
			}
			s.uploads[id] = a
			if err := s.saveUploads(); err != nil {
				return nil, err
			}
		}
		return stagedCompletionReply(id, a), nil
	case "upload_abort":
		// Accepted data belongs to the node queue, not the client's transfer task.
		if !a.Accepted {
			_ = os.Remove(s.runtime.stagedPath(id))
			delete(s.uploads, id)
		}
		state := "aborted"
		if a.Accepted {
			state = "staged"
		}
		return map[string]any{"upload_id": id, "state": state, "storage_area": area}, s.saveUploads()
	}
	return nil, errors.New("unsupported staged upload operation")
}

func (s *service) acceptStagedUpload(id string, a *upload, values map[string]string) error {
	stat, err := os.Stat(s.runtime.stagedPath(id))
	if err != nil || stat.Size() != a.Size || a.Offset != a.Size {
		return errors.New("incomplete upload")
	}
	a.Accepted = true
	a.Kind = kindOf(a.Target, false, values["kind"])
	a.MediaType = mediaTypeOf(a.Target, a.Kind)
	return nil
}

func stagedCompletionReply(id string, a upload) map[string]any {
	state := "staged"
	if a.Complete {
		state = "committed"
	}
	return map[string]any{"upload_id": id, "storage_area": a.Area, "storage_state": state, "object": stagedObject(a)}
}

func stagedBeginReply(id string, a upload) map[string]any {
	return map[string]any{"upload_id": id, "target_path": a.Target, "next_offset": a.Offset,
		"chunk_size": uploadMaxChunkSize, "min_chunk_size": uploadMinChunkSize, "max_chunk_size": uploadMaxChunkSize,
		"node_staging": 1, "storage_area": a.Area, "expires_in_seconds": uploadIdleSeconds(a.Area)}
}

func stagedObject(a upload) map[string]any {
	state := "staged"
	cid := ""
	if a.Complete {
		state = "committed"
		cid = a.ImportedCID
	}
	return map[string]any{"path": a.Target, "object_id": a.Target, "display_name": baseName(a.Target),
		"parent_path": parentID(a.Target), "parent_id": parentID(a.Target), "kind": a.Kind,
		"media_type": a.MediaType, "plaintext_size": a.Size, "content_id": cid, "storage_state": state}
}

func (s *service) includeStagedUploads(result map[string]any, uid, area string, values map[string]string) {
	objects, ok := result["objects"].([]map[string]any)
	if !ok {
		return
	}
	seen := map[string]bool{}
	for _, object := range objects {
		seen[str(object, "path")] = true
	}
	root := str(result, "root_path")
	appendObject := func(object map[string]any) {
		path := str(object, "path")
		if path == root || seen[path] {
			return
		}
		if root != "/" && !strings.HasPrefix(path, root+"/") {
			return
		}
		if values["recursive"] == "false" && parentPath(path) != root {
			return
		}
		if values["folders_only"] == "true" && str(object, "kind") != "folder" {
			return
		}
		if len(objects) >= maxItems {
			result["truncated"] = true
			return
		}
		objects = append(objects, object)
		seen[path] = true
	}
	for _, a := range s.uploads {
		if !a.Local || !a.Accepted || a.Complete || a.UserID != uid || a.Area != area {
			continue
		}
		// Logical parents are part of the durable file receipt; no MiMei
		// directory commits are needed before the next file can be received.
		for parent := parentPath(a.Target); parent != "/"; parent = parentPath(parent) {
			appendObject(map[string]any{"path": parent, "object_id": parent, "display_name": baseName(parent),
				"parent_path": parentID(parent), "parent_id": parentID(parent), "kind": "folder", "plaintext_size": 0})
		}
		appendObject(stagedObject(a))
	}
	result["objects"] = objects
}

func (s *service) hasStagedDirectory(uid, area, root string) bool {
	if root == "/" || root == "" {
		return false
	}
	for _, a := range s.uploads {
		if a.Local && a.Accepted && !a.Complete && a.UserID == uid && a.Area == area && strings.HasPrefix(a.Target, root+"/") {
			return true
		}
	}
	return false
}

// One conversion worker bounds CPU/I/O, resumes after restart and retries
// without the phone polling. Upload reception does not take its drive gate.
func (s *service) processStagedUploads() {
	// Reclaim a crash between creating an ingress file and journaling it.
	s.mu.Lock()
	live := map[string]bool{}
	for id, a := range s.uploads {
		if a.Local {
			live[digest(id)] = true
		}
	}
	entries, _ := os.ReadDir(filepath.Join(s.cfg.StateDir, "incoming"))
	for _, entry := range entries {
		if !entry.IsDir() && len(entry.Name()) == 64 && !live[entry.Name()] {
			_ = os.Remove(filepath.Join(s.cfg.StateDir, "incoming", entry.Name()))
		}
	}
	s.mu.Unlock()
	for {
		s.mu.Lock()
		ids := []string{}
		if !s.fatal {
			for id, a := range s.uploads {
				if !a.Local {
					continue
				}
				if a.Complete {
					_ = os.Remove(s.runtime.stagedPath(id))
				}
				if a.Complete || !a.Accepted {
					if a.Expires < now() {
						_ = os.Remove(s.runtime.stagedPath(id))
						delete(s.uploads, id)
					}
				} else {
					ids = append(ids, id)
				}
			}
			_ = s.saveUploads()
		}
		s.mu.Unlock()
		for _, id := range ids {
			if !s.waitForIngressIdle(id) {
				continue
			}
			s.convertStagedUpload(id)
		}
		time.Sleep(15 * time.Second)
	}
}

func (s *service) convertStagedUpload(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	a, ok := s.uploads[id]
	u := s.state.Users[a.UserID]
	if s.fatal || !ok || u == nil || u.State != "active" || !active(u.Devices[a.DeviceID]) {
		return
	}
	owner, err := storageUser(u, a.Area)
	if err != nil {
		return
	}
	// Only this container's gate: an import can take a minute, and Files
	// operations use their own. Revocation takes both, so it still waits.
	unlock := s.lockDrive(owner.DriveMID)
	defer unlock()
	// Revocation can run while waiting for the drive gate.
	a, ok = s.uploads[id]
	if s.fatal || !ok || !a.Accepted || a.Complete || u.State != "active" || !active(u.Devices[a.DeviceID]) {
		return
	}
	s.mu.Unlock()
	cid, err := s.importStagedUpload(id, a, owner)
	s.mu.Lock()
	current, live := s.uploads[id]
	if err != nil {
		// Retry with a fresh authority session next time; diagnostics contain no
		// user paths, file contents or credentials.
		s.runtime.forget(owner)
		log.Print("LifeDrive queued upload conversion deferred; retained for retry")
		return
	}
	if !live {
		return
	}
	current.Complete = true
	current.ImportedCID = cid
	current.Expires = now() + uploadIdleSeconds(current.Area)
	s.uploads[id] = current
	if s.saveUploads() == nil {
		_ = os.Remove(s.runtime.stagedPath(id))
	}
}

func (s *service) importStagedUpload(id string, a upload, owner *user) (string, error) {
	rt := s.runtime
	sid, err := rt.login(owner)
	if err != nil {
		return "", err
	}
	// Reconcile an ambiguous commit before creating/writing any new scratch.
	if a.ImportedCID != "" {
		links, err := rt.rpc.FilesLs(sid, mimeiURL(owner.DriveMID, "last", parentPath(a.Target)))
		if err == nil {
			for _, link := range links {
				if link.Name == baseName(a.Target) && link.Hash == a.ImportedCID && int64(link.Size) == a.Size {
					if validMID(a.Scratch) {
						_, _ = rt.rpc.MMDelVers(sid, a.Scratch)
					}
					return a.ImportedCID, nil
				}
			}
		}
	}
	f, err := os.Open(rt.stagedPath(id))
	if err != nil {
		return "", err
	}
	defer f.Close()
	begun, err := rt.uploadBegin(sid, owner, map[string]string{"name": baseName(a.Target), "parent_path": parentPath(a.Target), "size": fmt.Sprint(a.Size), "upload_token": id})
	if err != nil {
		return "", err
	}
	handle, scratch := str(begun, "upload_id"), str(begun, "scratch_mid")
	defer rt.rpc.MMClose(handle)
	// Persist scratch authority before importing. Abort/recovery can then clean
	// it up, and a restart reuses the deterministic server-generated token.
	s.mu.Lock()
	current, live := s.uploads[id]
	if !live || s.fatal {
		s.mu.Unlock()
		return "", errors.New("upload no longer active")
	}
	current.Handle = handle
	current.Scratch = scratch
	s.uploads[id] = current
	err = s.saveUploads()
	s.mu.Unlock()
	if err != nil {
		return "", err
	}
	buffer := make([]byte, uploadInitialChunkSize)
	for offset := int64(0); offset < a.Size; {
		if !s.waitForIngressIdle(id) {
			return "", errors.New("upload processing stopped")
		}
		count := int64(len(buffer))
		if count > a.Size-offset {
			count = a.Size - offset
		}
		n, err := io.ReadFull(f, buffer[:count])
		if err != nil {
			return "", err
		}
		written, err := rt.rpc.MFSetData(handle, buffer[:n], offset)
		if err != nil {
			return "", err
		}
		if written != n {
			return "", io.ErrShortWrite
		}
		offset += int64(n)
	}
	actual, err := rt.rpc.MFGetSize(handle)
	if err != nil || actual != a.Size {
		return "", errors.New("imported size mismatch")
	}
	if err := rt.rpc.MMClose(handle); err != nil {
		return "", err
	}
	if !s.waitForIngressIdle(id) {
		return "", errors.New("upload processing stopped")
	}
	if _, err := rt.rpc.MMBackup(sid, scratch, "upload", "delref=false"); err != nil {
		return "", err
	}
	stat, err := rt.rpc.FilesStat(sid, mimeiURL(scratch, "last", "/"))
	if err != nil {
		return "", err
	}
	fields, _ := normalize(stat).(map[string]any)
	cid := str(fields, "hash")
	if cid == "" {
		cid = str(fields, "Hash")
	}
	if cid == "" {
		return "", errors.New("missing imported content id")
	}
	s.mu.Lock()
	current, live = s.uploads[id]
	if !live || s.fatal {
		s.mu.Unlock()
		return "", errors.New("upload no longer active")
	}
	current.ImportedCID = cid
	s.uploads[id] = current
	err = s.saveUploads()
	s.mu.Unlock()
	if err != nil {
		return "", err
	}
	// Rebuild the private tree under the drive gate and publish the finalized
	// immutable scratch. Keep ingress bytes until last is read back.
	if err := rt.resetUploadStage(sid, owner); err != nil {
		return "", err
	}
	_, err = rt.publishUpload(sid, owner, map[string]string{"upload_id": handle, "scratch_mid": scratch,
		"target_path": a.Target, "size": fmt.Sprint(a.Size), "kind": a.Kind, "mime_type": a.MediaType}, a.Size, true)
	return cid, err
}

// Authenticated previews/downloads can read accepted originals while the node
// converts them. Reads never expose a spool path or grant access by upload ID.
// Caller holds s.mu and has already checked current account/device access.
func (s *service) stagedRead(uid, area, op string, values map[string]string) (map[string]any, bool, error) {
	if op != "file_get_info" && op != "file_read" {
		return nil, false, nil
	}
	path, err := objectPath(values)
	if err != nil {
		return nil, false, nil
	}
	for id, a := range s.uploads {
		if !a.Local || !a.Accepted || a.Complete || a.UserID != uid || a.Area != area || a.Target != path {
			continue
		}
		if op == "file_get_info" {
			return map[string]any{"path": path, "object_id": path, "plaintext_size": a.Size, "media_type": a.MediaType, "supports_ranges": true}, true, nil
		}
		start := parseInt64(values["start"], 0)
		count := parseInt64(values["count"], maxReadChunk)
		if count > maxReadChunk {
			count = maxReadChunk
		}
		if start < 0 || count <= 0 {
			return nil, true, errors.New("invalid read range")
		}
		f, err := os.Open(s.runtime.stagedPath(id))
		if err != nil {
			return nil, true, err
		}
		defer f.Close()
		bytes := make([]byte, count)
		n, err := f.ReadAt(bytes, start)
		if err != nil && err != io.EOF {
			return nil, true, err
		}
		return map[string]any{"path": path, "object_id": path, "start": start, "count": n, "plaintext_size": a.Size, "eof": start+int64(n) >= a.Size, "bytes": bytes[:n]}, true, nil
	}
	return nil, false, nil
}

func (s *service) readStoredFile(owner *user, uid, area, op string, values map[string]string) (map[string]any, error) {
	s.mu.Lock()
	result, handled, err := s.stagedRead(uid, area, op, values)
	s.mu.Unlock()
	if handled {
		return result, err
	}
	return s.runtime.entry(owner, op, values, nil)
}

func (s *service) discardUpload(id string, u *user, a upload) {
	if a.Local {
		_ = os.Remove(s.runtime.stagedPath(id))
	}
	if a.Handle != "" || a.Scratch != "" {
		s.runtime.abort(u, a)
	}
}

func (s *service) stagedMutationPending(uid, area string, r request) bool {
	switch r.Op {
	case "object_move", "object_copy", "object_trash", "object_purge", "share_create":
	default:
		return false
	}
	path := r.Values["path"]
	if r.Op == "object_move" || r.Op == "object_copy" {
		path = r.Values["source_path"]
	}
	if path == "" {
		return false
	}
	for _, a := range s.uploads {
		if a.Local && a.Accepted && !a.Complete && a.UserID == uid && a.Area == area && (a.Target == path || strings.HasPrefix(a.Target, path+"/")) {
			return true
		}
	}
	return false
}

// Incoming bytes always take priority. Pause new conversion work until the
// phone has stopped sending for 15 seconds, including between import chunks.
// No service mutex is held while waiting; ingress never needs the drive gate.
func (s *service) waitForIngressIdle(id string) bool {
	for {
		s.mu.Lock()
		a, ok := s.uploads[id]
		stopped := s.fatal || !ok || !a.Accepted || a.Complete
		idle := time.Since(s.lastIngress) >= 15*time.Second
		s.mu.Unlock()
		if stopped {
			return false
		}
		if idle {
			return true
		}
		time.Sleep(time.Second)
	}
}
