package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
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

func createStagedFile(path string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	err = f.Sync()
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		// The directory entry must be durable before the journal names it.
		err = syncDirectory(filepath.Dir(path))
	}
	if err != nil {
		_ = os.Remove(path)
	}
	return err
}

func writeStagedChunk(path string, chunk []byte, offset int64) (int, error) {
	f, err := os.OpenFile(path, os.O_WRONLY, 0600)
	if err != nil {
		return 0, err
	}
	n, err := f.WriteAt(chunk, offset)
	if err == nil && n != len(chunk) {
		err = io.ErrShortWrite
	}
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	return n, err
}

// The upload journal is rewritten only when it differs from what is on disk.
// Reads and other unrelated requests then cost no fsync here.
//
// A transfer in progress journals neither its offset nor its idle expiry: both
// change with every chunk, and rewriting the journal per chunk cost two fsyncs
// each time. The chunk is already fsynced into the spool file, so the file's
// size is the durable offset; restoreUploadProgress rebuilds both at startup.
// The journal therefore changes at begin and at acceptance, not per chunk.
func (s *service) saveUploads() error {
	journal := make(map[string]upload, len(s.uploads))
	for id, a := range s.uploads {
		if a.Local && !a.Accepted {
			a.Offset, a.Expires = 0, 0
		}
		journal[id] = a
	}
	data, err := json.MarshalIndent(journal, "", "  ")
	if err == nil && bytes.Equal(data, s.uploadsOnDisk) {
		return nil
	}
	if err == nil {
		err = atomicBytes(filepath.Join(s.cfg.StateDir, "uploads.json"), data)
	}
	if err != nil {
		s.fatal = true
		return errors.New("upload recovery storage unavailable")
	}
	s.uploadsOnDisk = data
	return nil
}

// Rebuilds what saveUploads leaves out for transfers that were still receiving
// when the service stopped. The spool file holds exactly the bytes whose chunk
// was fsynced; a missing file restarts the transfer from zero.
func (s *service) restoreUploadProgress() {
	for id, a := range s.uploads {
		if !a.Local || a.Accepted {
			continue
		}
		a.Offset = 0
		if stat, err := os.Stat(s.runtime.stagedPath(id)); err == nil {
			a.Offset = min(stat.Size(), a.Size)
		}
		a.Expires = now() + uploadIdleSeconds(a.Area)
		s.uploads[id] = a
	}
}

// Frees uploads that have received no bytes within their idle window. Accepted
// files belong to the node and never expire. Caller holds s.mu, which every
// write also holds, so no chunk is being written meanwhile.
func (s *service) expireIdleUploads() {
	changed := false
	for id, a := range s.uploads {
		if !a.Accepted && a.Expires < now() && !s.uploadBusy[id] {
			s.discardUpload(id, s.state.Users[a.UserID], a)
			delete(s.uploads, id)
			changed = true
		}
	}
	if changed {
		_ = s.saveUploads()
	}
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

// Called with s.mu held, after authentication; catalog lookups release it.
func (s *service) stagedUpload(u *user, d *device, area string, r request) (any, error) {
	id := r.Values["upload_id"]
	s.lastIngress = time.Now()
	if r.Op == "upload_begin" {
		s.expireIdleUploads()
		name := cleanName(r.Values["name"])
		size := parseInt64(r.Values["size"], -1)
		parent, err := normalizeDirectory(r.Values["parent_path"])
		if err != nil || name == "" || size < 0 {
			return nil, errors.New("invalid upload")
		}
		// Bind an existing destination folder by its stable ID, so renaming or
		// moving it during the transfer does not misplace the file. A backup
		// folder that does not exist yet is created at commit.
		owner := *u
		owner.Devices = nil
		s.mu.Unlock()
		parentID := ""
		lookupErr := s.runtime.readCatalog(&owner, func(ix *catalogIndex) error {
			folder, e := catalogResolve(ix, area, parent)
			if e == nil && folder.Kind == "folder" {
				parentID = folder.ID
			} else if area == "files" {
				return errors.New("upload destination folder not found")
			}
			return nil
		})
		s.mu.Lock()
		if lookupErr != nil {
			return nil, lookupErr
		}
		if s.fatal || u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked")
		}
		target := joinPath(parent, name)
		chatVersion := parseInt64(r.Values["chat_revision"], 0)
		if archive := archiveForUpload(area, target); archive != "" && chatVersion != chatRevision(u, archive) {
			return nil, errors.New("chat history was deleted; refresh the backup before uploading again")
		}
		token := r.Values["upload_token"]
		if len(token) > 256 {
			return nil, errors.New("invalid upload token")
		}
		// A lost acceptance reply must not enqueue the same backup twice. A
		// client that names its transfer is matched on that name as well.
		for existingID, a := range s.uploads {
			if a.Local && !a.Complete && a.UploadToken == token && a.UserID == u.ID && a.DeviceID == d.ID && a.Area == area && a.Target == target && a.Size == size && a.ExpectedCID == r.Values["expected_content_id"] && a.TargetParentID == parentID && a.ContentGeneration == u.ContentGeneration && a.Failed == "" && (a.Accepted || a.Expires >= now()) {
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
		if err := createStagedFile(s.runtime.stagedPath(id)); err != nil {
			return nil, err
		}
		a := upload{ChatRevision: chatVersion, UploadToken: token, ContentGeneration: u.ContentGeneration, UserID: u.ID, DeviceID: d.ID, Area: area, Target: target, TargetParentID: parentID, ExpectedCID: r.Values["expected_content_id"], Size: size, Local: true, Expires: now() + uploadIdleSeconds(area)}
		s.uploads[id] = a
		if err := s.saveUploads(); err != nil {
			return nil, err
		}
		return stagedBeginReply(id, a), nil
	}
	a, ok := s.uploads[id]
	if !ok && (r.Op == "upload_complete" || r.Op == "upload_write") {
		result, err := s.catalogUploadReceipt(u, d.ID, id)
		if err != nil {
			return nil, err
		}
		if str(result, "storage_area") != area {
			return nil, errors.New("upload belongs to another area")
		}
		return result, nil
	}
	if !ok || !a.Local || a.UserID != u.ID || a.DeviceID != d.ID || a.Area != area || (!a.Accepted && a.Expires < now()) {
		return nil, errors.New("upload expired or belongs to another device")
	}
	if r.Op != "upload_abort" && !currentChatUpload(u, a) {
		return nil, errors.New("chat history was deleted; refresh the backup before uploading again")
	}
	switch r.Op {
	case "upload_write":
		offset := parseInt64(r.Values["offset"], -1)
		if a.Accepted || offset != a.Offset || len(r.Chunk) == 0 || len(r.Chunk) > binaryChunkMaxSize || int64(len(r.Chunk)) > a.Size-a.Offset {
			return nil, errors.New("invalid upload offset or size")
		}
		// Write and fsync the chunk without s.mu. On gen8 (2026-12-14) one
		// chunk's fsync took 61 s while an import saturated the disk, and every
		// other request on the node waited behind it. uploadBusy keeps a second
		// write to this upload out until this one is journaled in memory.
		if s.uploadBusy == nil {
			s.uploadBusy = map[string]bool{}
		}
		if s.uploadBusy[id] {
			return nil, errors.New("upload chunk already in progress; retry shortly")
		}
		s.uploadBusy[id] = true
		s.mu.Unlock()
		n, err := writeStagedChunk(s.runtime.stagedPath(id), r.Chunk, offset)
		s.mu.Lock()
		delete(s.uploadBusy, id)
		if err != nil {
			return nil, err
		}
		if s.fatal || u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked")
		}
		// An abort, expiry or content reset may have dropped it meanwhile.
		if a, ok = s.uploads[id]; !ok || a.Accepted || a.Offset != offset {
			return nil, errors.New("upload expired or belongs to another device")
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
			committed, err := s.finishAccepted(u, id, r.Values["defer_conversion"] == "1", r.replyBy())
			if err != nil {
				return nil, err
			}
			for key, value := range committed {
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
		return s.finishAccepted(u, id, r.Values["defer_conversion"] == "1", r.replyBy())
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

// The node took responsibility for an accepted file; a catalog commit that
// fails for a transient reason leaves it staged (listed and readable here) for
// the worker to commit. Only a conflict is reported as a failure.
func (s *service) finishAccepted(u *user, id string, deferConversion bool, replyBy time.Time) (map[string]any, error) {
	// Backup clients can move to the next transfer as soon as the bytes and
	// acceptance journal are durable. Conversion uses the existing worker and
	// never runs under this request. Files keeps synchronous conflict reporting.
	if a, ok := s.uploads[id]; ok && a.Area == "backups" && deferConversion {
		if a.Failed != "" {
			return nil, errors.New(a.Failed)
		}
		s.wakeCommits()
		return stagedCompletionReply(id, a), nil
	}
	result, err := s.finishCatalogUpload(u, id, replyBy)
	if err == nil || errors.Is(err, errCatalogUploadConflict) {
		return result, err
	}
	s.wakeCommits()
	a, ok := s.uploads[id]
	if !ok {
		return nil, err
	}
	return stagedCompletionReply(id, a), nil
}

func (s *service) acceptStagedUpload(id string, a *upload, values map[string]string) error {
	stat, err := os.Stat(s.runtime.stagedPath(id))
	if err != nil || stat.Size() != a.Size || a.Offset != a.Size {
		return errors.New("incomplete upload")
	}
	if expected := values["expected_content_id"]; expected != "" {
		if a.ExpectedCID != "" && expected != a.ExpectedCID {
			return errors.New("replacement expectation changed")
		}
		a.ExpectedCID = expected
	}
	a.Accepted = true
	a.AcceptedAt = now()
	a.Kind = kindOf(a.Target, false, values["kind"])
	a.MediaType = mediaTypeOf(a.Target, a.Kind)
	return nil
}

func stagedCompletionReply(id string, a upload) map[string]any {
	return map[string]any{"upload_id": id, "storage_area": a.Area, "storage_state": stagedState(a), "object": stagedObject(a)}
}

func stagedState(a upload) string {
	switch {
	case a.Complete:
		return "committed"
	case a.Failed != "":
		return "failed"
	}
	return "staged"
}

func stagedBeginReply(id string, a upload) map[string]any {
	return map[string]any{"upload_id": id, "target_path": a.Target, "target_parent_id": a.TargetParentID, "next_offset": a.Offset,
		"chunk_size": uploadMaxChunkSize, "min_chunk_size": uploadMinChunkSize, "max_chunk_size": uploadMaxChunkSize,
		"node_staging": 1, "binary_chunks": 1, "binary_max_chunk_size": binaryChunkMaxSize, "storage_area": a.Area, "expires_in_seconds": uploadIdleSeconds(a.Area)}
}

func stagedObject(a upload) map[string]any {
	cid := ""
	if a.Complete {
		cid = a.ImportedCID
	}
	object := map[string]any{"path": a.Target, "object_id": a.Target, "display_name": baseName(a.Target),
		"parent_path": parentID(a.Target), "parent_id": parentID(a.Target), "kind": a.Kind,
		"media_type": a.MediaType, "plaintext_size": a.Size, "content_id": cid, "storage_state": stagedState(a)}
	if a.Failed != "" {
		object["storage_error"] = a.Failed
	}
	return object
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
		// A failed upload is not in the drive: nothing reads, moves or deletes
		// it, so listing it showed a file no client could open or remove. Its
		// uploader learned of the failure from upload_complete.
		if !a.Local || !a.Accepted || a.Complete || a.Failed != "" || a.UserID != uid || a.Area != area {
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

// errImportRunning reports that a staged file's import is still running in
// Leither. The upload stays staged; the finished import wakes the commit worker.
var errImportRunning = errors.New("import still running")

// errReplyDue reports that an upload request reached its reply deadline before
// its catalog write could start. The upload stays staged for the worker.
var errReplyDue = errors.New("upload reply deadline reached")

// importWait is how long a caller without a client waiting on it (the commit
// worker, network imports, conversions, request-link deliveries) waits for an
// import before leaving the file staged.
const importWait = 30 * time.Second

// uploadReplyBudget is how long after it arrived an upload request may run
// before it must answer. Every client request reaches this service through
// the MApp's HouseholdRequest/HouseholdChunk bridge, which gives up after 60 s
// (lifedrive-server/household_transport.go); the rest of that minute is left
// for the one catalog write that follows (about 10 s on gen8's busy disk) and
// the reply. When the budget runs out, whatever was slow -- the import, the
// wait for the global lock or the drive gate -- the request answers "staged"
// and the commit worker finishes the file. Before this, a fixed 2-minute
// import wait made gen8 commit a 112 MB video on 2026-12-14 after 2m5s while
// the phone had already been told "household service: context deadline
// exceeded".
const uploadReplyBudget = 40 * time.Second

// replyBy is when an upload request must stop waiting and answer.
func (r request) replyBy() time.Time {
	if r.arrived.IsZero() {
		return time.Now().Add(importWait)
	}
	return r.arrived.Add(uploadReplyBudget)
}

type stagedImport struct {
	done chan struct{}
	cid  string
	err  error
}

// importStagedFile imports one accepted upload into IPFS from node ingress and
// returns its content ID. This service and Leither share the node's disk, so
// IpfsAdd reads the received file directly and no bytes cross the RPC. The
// catalog then references the CID, which is what keeps the imported blocks.
//
// Leither keeps importing after its caller stops waiting, so each file has at
// most one import, run without an RPC deadline. Callers wait until their
// deadline and may join it again later. On 2026-11-24 gen8 ran six imports of one
// 268 MB video at once, each started after the previous one's three-minute RPC
// deadline, and its data disk stayed saturated until they ended.
func (rt *runtime) importStagedFile(sid, path string, size int64, until time.Time) (string, error) {
	stat, err := os.Stat(path)
	if err != nil || !stat.Mode().IsRegular() || stat.Size() != size {
		return "", errors.New("incomplete upload")
	}
	rt.importsMu.Lock()
	if rt.imports == nil {
		rt.imports = map[string]*stagedImport{}
	}
	job := rt.imports[path]
	if job == nil {
		job = &stagedImport{done: make(chan struct{})}
		rt.imports[path] = job
		go func() {
			job.cid, job.err = rt.rpc.IpfsAdd(sid, path)
			if job.err == nil && job.cid == "" {
				job.err = errors.New("missing imported content id")
			}
			close(job.done)
			if rt.importDone != nil {
				rt.importDone()
			}
		}()
	}
	rt.importsMu.Unlock()
	// The serial link worker has no waiting browser. Join this import to
	// completion so a long import cannot overlap the next file's import.
	var deadline <-chan time.Time
	if !until.IsZero() {
		timer := time.NewTimer(max(time.Until(until), 0))
		defer timer.Stop()
		deadline = timer.C
	}
	select {
	case <-job.done:
	case <-deadline:
		// A deadline already passed fires at once; an import that has ended
		// still counts.
		select {
		case <-job.done:
		default:
			return "", errImportRunning
		}
	}
	rt.importsMu.Lock()
	if rt.imports[path] == job {
		delete(rt.imports, path)
	}
	rt.importsMu.Unlock()
	return job.cid, job.err
}

// importRunning reports whether a staged file's import has not ended yet.
func (rt *runtime) importRunning(path string) bool {
	rt.importsMu.Lock()
	defer rt.importsMu.Unlock()
	if job := rt.imports[path]; job != nil {
		select {
		case <-job.done:
		default:
			return true
		}
	}
	return false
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
	// A CID-bound read must keep the catalog version it requested. Pending
	// replacements must never be served under a previous version's CID.
	if values["content_id"] != "" || values["committed_only"] == "true" {
		return nil, false, nil
	}
	selected := ""
	var latest upload
	var latestModified int64
	for id, candidate := range s.uploads {
		if !candidate.Local || !candidate.Accepted || candidate.Failed != "" || candidate.UserID != uid || candidate.Area != area || candidate.Target != path {
			continue
		}
		if owner := s.state.Users[uid]; owner == nil || candidate.ContentGeneration != owner.ContentGeneration || !currentChatUpload(owner, candidate) {
			continue
		}
		modified := int64(0)
		if info, e := os.Stat(s.runtime.stagedPath(id)); e == nil {
			modified = info.ModTime().UnixNano()
		}
		if selected == "" || candidate.AcceptedAt > latest.AcceptedAt || (candidate.AcceptedAt == latest.AcceptedAt && (modified > latestModified || (modified == latestModified && id > selected))) {
			selected, latest, latestModified = id, candidate, modified
		}
	}
	if selected != "" && !latest.Complete {
		id, a := selected, latest
		if op == "file_get_info" {
			return map[string]any{"path": path, "object_id": path, "plaintext_size": a.Size, "media_type": a.MediaType, "supports_ranges": true, "storage_state": stagedState(a)}, true, nil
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
		if a.Local && a.Accepted && !a.Complete && a.Failed == "" && a.UserID == uid && a.Area == area && (a.Target == path || strings.HasPrefix(a.Target, path+"/")) {
			return true
		}
	}
	return false
}
