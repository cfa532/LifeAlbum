package main

import (
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"sort"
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
	return map[string]any{"upload_id": id, "target_path": a.Target, "next_offset": a.Offset,
		"chunk_size": uploadMaxChunkSize, "min_chunk_size": uploadMinChunkSize, "max_chunk_size": uploadMaxChunkSize,
		"node_staging": 1, "storage_area": a.Area, "expires_in_seconds": uploadIdleSeconds(a.Area)}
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
				} else if a.Failed == "" {
					ids = append(ids, id)
				}
			}
			_ = s.saveUploads()
		}
		s.mu.Unlock()
		for _, batch := range stagedBatches(s, ids) {
			s.mu.Lock()
			due := s.commitDue(batch, time.Now())
			s.mu.Unlock()
			if !due || !s.waitForIngressIdle(batch[0], ingressWaitLimit) {
				continue
			}
			s.convertStagedBatch(batch)
		}
		s.mu.Lock()
		s.clearCommitRequests()
		s.mu.Unlock()
		time.Sleep(15 * time.Second)
	}
}

// Queued uploads are committed to their drive in batches. Every MFSetCid pins
// the whole drive tree recursively, which took 51 seconds for a 12,210-block
// backup drive and grows with every file. Committing one version per file made
// a backlog of photos cost one full-tree pin each, past the RPC deadline, so
// conversions failed and were retried indefinitely. A batch copies all of its
// files into the working tree and pins once.
const (
	stagedBatchFiles = 64
	stagedBatchBytes = int64(512 * 1024 * 1024)
)

// stagedBatches groups converting uploads by account, storage area and device
// (each device commits to its own backup container), in a stable order,
// bounded by stagedBatchFiles and stagedBatchBytes.
func stagedBatches(s *service, ids []string) [][]string {
	s.mu.Lock()
	defer s.mu.Unlock()
	sort.Slice(ids, func(i, j int) bool {
		a, b := s.uploads[ids[i]], s.uploads[ids[j]]
		if keyA, keyB := a.UserID+"\x00"+a.Area+"\x00"+a.DeviceID, b.UserID+"\x00"+b.Area+"\x00"+b.DeviceID; keyA != keyB {
			return keyA < keyB
		}
		return a.Target < b.Target
	})
	batches := [][]string{}
	var current []string
	var bytes int64
	group := ""
	for _, id := range ids {
		a := s.uploads[id]
		key := a.UserID + "\x00" + a.Area + "\x00" + a.DeviceID
		if len(current) > 0 && (key != group || len(current) >= stagedBatchFiles || bytes+a.Size > stagedBatchBytes) {
			batches = append(batches, current)
			current, bytes = nil, 0
		}
		group = key
		current = append(current, id)
		bytes += a.Size
	}
	if len(current) > 0 {
		batches = append(batches, current)
	}
	// Take one batch from each device in turn, so a phone with a large backlog
	// does not hold every other device's backups until it has finished.
	groups := [][][]string{}
	index := map[string]int{}
	for _, batch := range batches {
		a := s.uploads[batch[0]]
		key := a.UserID + "\x00" + a.Area + "\x00" + a.DeviceID
		i, ok := index[key]
		if !ok {
			i = len(groups)
			index[key] = i
			groups = append(groups, nil)
		}
		groups[i] = append(groups[i], batch)
	}
	ordered := make([][]string, 0, len(batches))
	for round := 0; len(ordered) < len(batches); round++ {
		for _, group := range groups {
			if round < len(group) {
				ordered = append(ordered, group[round])
			}
		}
	}
	return ordered
}

// stagedItem is one upload of a batch, written into the drive's working tree.
type stagedItem struct {
	id      string
	upload  upload
	cid     string
	scratch string
}

func (s *service) convertStagedBatch(ids []string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	first, ok := s.uploads[ids[0]]
	u := s.state.Users[first.UserID]
	if s.fatal || !ok || u == nil || u.State != "active" {
		return
	}
	owner, err := storageUser(u, first.Area)
	if err != nil {
		return
	}
	legacy := ""
	if first.Area == "backups" {
		// Backups commit to the uploading device's own container. Uploads
		// committed to the legacy container by earlier builds are still
		// recognised there.
		legacy = owner.DriveMID
		provisioning := "device:" + first.DeviceID
		if !s.commitAllowed(provisioning, time.Now()) {
			return
		}
		mid, err := s.ensureDeviceContainer(u, first.DeviceID)
		s.recordCommit(provisioning, err == nil, err != nil, time.Now())
		if err != nil {
			// Leither forgets every session when it restarts; retry with a
			// fresh one.
			s.runtime.forget(owner)
			log.Printf("LifeDrive device backup container unavailable; retained for retry error=%q", err.Error())
			return
		}
		if s.fatal || u.State != "active" {
			return
		}
		owner = containerOwner(u, mid)
	}
	if !s.commitAllowed(owner.DriveMID, time.Now()) {
		return
	}
	// Only this container's gate: a batch can take minutes, and Files
	// operations use their own. Revocation takes both, so it still waits.
	unlock := s.lockDrive(owner.DriveMID)
	defer unlock()
	// Revocation can run while waiting for the drive gate.
	pending := map[string]upload{}
	for _, id := range ids {
		a, ok := s.uploads[id]
		if ok && !s.fatal && a.Accepted && !a.Complete && a.Failed == "" && u.State == "active" && active(u.Devices[a.DeviceID]) {
			pending[id] = a
		}
	}
	if len(pending) == 0 {
		return
	}
	s.mu.Unlock()
	started := time.Now()
	result := s.importStagedBatch(ids, pending, owner, legacy)
	s.mu.Lock()
	s.recordCommit(owner.DriveMID, result.version != "", len(result.retry) > 0 && len(result.done) == 0, time.Now())
	if legacy != "" && result.version != "" {
		s.retainDeviceVersions(u, first.DeviceID, owner.DriveMID, result.version)
	}
	// Diagnostics contain no user paths, file contents or credentials.
	for id, failure := range result.retry {
		log.Printf("LifeDrive queued upload conversion deferred; retained for retry size=%d error=%q", pending[id].Size, redactTarget(failure.Error(), pending[id].Target))
	}
	if len(result.retry) > 0 {
		// Retry with a fresh authority session next time.
		s.runtime.forget(owner)
	}
	changed := false
	for id, failure := range result.rejected {
		current, live := s.uploads[id]
		if !live {
			continue
		}
		current.Failed = failure.Error()
		s.uploads[id] = current
		changed = true
		log.Printf("LifeDrive queued upload conversion failed; kept, not retried size=%d error=%q", pending[id].Size, failure.Error())
	}
	saved := []string{}
	for id, cid := range result.done {
		current, live := s.uploads[id]
		if !live {
			continue
		}
		current.Complete = true
		current.ImportedCID = cid
		current.Expires = now() + uploadIdleSeconds(current.Area)
		s.uploads[id] = current
		saved = append(saved, id)
		changed = true
	}
	if len(saved) > 0 {
		log.Printf("LifeDrive queued upload batch committed files=%d deferred=%d failed=%d duration_ms=%d", len(saved), len(result.retry), len(result.rejected), time.Since(started).Milliseconds())
	}
	if changed && s.saveUploads() == nil {
		for _, id := range saved {
			_ = os.Remove(s.runtime.stagedPath(id))
		}
	}
}

// batchResult sorts a batch's uploads by outcome: committed (with content
// ID), retried on a later pass, or rejected for good.
type batchResult struct {
	done     map[string]string
	retry    map[string]error
	rejected map[string]error
	// version is the container version committed, if any.
	version string
}

var errTargetConflict = errors.New("lifedrive.file.already_exists")

// importStagedBatch adds every pending upload to the drive's working tree and
// commits them as one version. Caller holds the drive gate and not s.mu.
//
// Each file is written to its own staging MiMei and copied into the tree (see
// importStagedFile); only the batch commit pins the drive tree.
func (s *service) importStagedBatch(ids []string, pending map[string]upload, owner *user, legacy string) batchResult {
	rt := s.runtime
	result := batchResult{done: map[string]string{}, retry: map[string]error{}, rejected: map[string]error{}}
	retryAll := func(items []stagedItem, err error) batchResult {
		for _, item := range items {
			result.retry[item.id] = err
		}
		return result
	}
	sid, err := rt.login(owner)
	if err != nil {
		for id := range pending {
			result.retry[id] = err
		}
		return result
	}
	items := []stagedItem{}
	for _, id := range ids {
		a, ok := pending[id]
		if !ok {
			continue
		}
		// An earlier commit may have landed after its reply was lost, in this
		// container or, before devices had their own, the legacy one.
		if a.ImportedCID != "" && (rt.committedFile(sid, owner, a, a.ImportedCID) ||
			legacy != "" && legacy != owner.DriveMID && rt.committedFile(sid, containerOwner(owner, legacy), a, a.ImportedCID)) {
			result.done[id] = a.ImportedCID
			continue
		}
		items = append(items, stagedItem{id: id, upload: a})
	}
	if len(items) == 0 {
		return result
	}
	// A quick node-Files listing first: when Leither's Files tree is
	// unresponsive, every call below would wait out its full deadline.
	if err := rt.probeFiles(sid); err != nil {
		return retryAll(items, err)
	}
	// Rebuild the private tree from last under the drive gate, add the whole
	// batch, then flush and commit once.
	if err := rt.resetUploadStage(sid, owner); err != nil {
		return retryAll(items, err)
	}
	written := []stagedItem{}
	for _, item := range items {
		target := item.upload.Target
		source, scratch, cid, err := s.importStagedFile(sid, item.id, item.upload, owner)
		if err != nil {
			result.retry[item.id] = publishFailed("add", err, target, owner.DriveMID)
			continue
		}
		targetWork := workPath(owner, target)
		if _, err := rt.rpc.FilesStat(sid, targetWork); err == nil {
			// The tree was just rebuilt from last, so the path is committed.
			// The same content there means this upload is already stored;
			// different content will not change on a retry.
			if rt.committedFile(sid, owner, item.upload, cid) {
				result.done[item.id] = cid
			} else {
				result.rejected[item.id] = errTargetConflict
			}
			continue
		}
		if _, err := rt.ensureDirectory(sid, workPath(owner, parentPath(target))); err != nil {
			result.retry[item.id] = publishFailed("ensure_directory", err, target, owner.DriveMID)
			continue
		}
		if err := rt.rpc.FilesCopy(sid, source, targetWork, false); err != nil {
			result.retry[item.id] = publishFailed("copy", err, target, owner.DriveMID)
			continue
		}
		// Record the content ID before committing, so a commit whose reply is
		// lost is recognised on the next pass instead of being written again.
		s.mu.Lock()
		current, live := s.uploads[item.id]
		if live {
			current.ImportedCID = cid
			s.uploads[item.id] = current
			err = s.saveUploads()
		}
		s.mu.Unlock()
		if !live || err != nil {
			result.retry[item.id] = errors.New("upload no longer active")
			continue
		}
		item.cid = cid
		item.scratch = scratch
		written = append(written, item)
	}
	if len(written) == 0 {
		_ = rt.resetUploadStage(sid, owner)
		return result
	}
	rootCID, err := rt.rpc.FilesFlush(sid, workRoot(owner))
	if err != nil {
		_ = rt.resetUploadStage(sid, owner)
		return retryAll(written, publishFailed("flush", err, "", owner.DriveMID))
	}
	version, err := rt.rpc.MFSetCid(sid, owner.DriveMID, rootCID)
	if err != nil {
		// The commit may still land after a timeout; the next pass reconciles
		// it through each upload's recorded ImportedCID.
		_ = rt.resetUploadStage(sid, owner)
		return retryAll(written, publishFailed("set_cid", err, "", owner.DriveMID))
	}
	result.version = version
	for _, item := range written {
		// Read the committed tree back before reporting the file as stored.
		if _, err := rt.rpc.FilesStat(sid, mimeiURL(owner.DriveMID, "last", item.upload.Target)); err != nil {
			result.retry[item.id] = publishFailed("read_back", err, item.upload.Target, owner.DriveMID)
			continue
		}
		result.done[item.id] = item.cid
		// The drive copy is content addressed, so releasing the staging
		// version leaves it intact and reclaims the duplicate reference.
		_, _ = rt.rpc.MMDelVers(sid, item.scratch)
	}
	return result
}

// committedFile reports whether the drive's last version already holds cid,
// at this upload's size, at its target.
func (rt *runtime) committedFile(sid string, owner *user, a upload, cid string) bool {
	links, err := rt.rpc.FilesLs(sid, mimeiURL(owner.DriveMID, "last", parentPath(a.Target)))
	if err != nil {
		return false
	}
	for _, link := range links {
		if link.Name == baseName(a.Target) && link.Hash == cid && int64(link.Size) == a.Size {
			return true
		}
	}
	return false
}

// importStagedFile writes one accepted upload into its own staging MiMei and
// commits that MiMei, returning the path to copy from and the content ID.
// Only the staging MiMei is pinned here (a handful of blocks); the drive tree
// is committed once per batch by the caller.
//
// IpfsAdd of the received file was tried first and dropped: on V0.24.23 it is
// asynchronous (AsyncIpfsAdd), returns a CID at once, and the CID still did
// not resolve at /ipfs/<cid> ten minutes later.
func (s *service) importStagedFile(sid, id string, a upload, owner *user) (source, scratch, cid string, err error) {
	rt := s.runtime
	f, err := os.Open(rt.stagedPath(id))
	if err != nil {
		return "", "", "", err
	}
	defer f.Close()
	// The upload ID is the token, so a retry reopens the same staging MiMei.
	begun, err := rt.uploadBegin(sid, owner, map[string]string{"name": baseName(a.Target), "parent_path": parentPath(a.Target), "size": fmt.Sprint(a.Size), "upload_token": id})
	if err != nil {
		return "", "", "", err
	}
	handle, scratch := str(begun, "upload_id"), str(begun, "scratch_mid")
	closed := false
	defer func() {
		if !closed {
			_ = rt.rpc.MMClose(handle)
		}
	}()
	// Record the staging MiMei so discarding the upload can release it.
	s.mu.Lock()
	current, live := s.uploads[id]
	if live {
		current.Scratch = scratch
		s.uploads[id] = current
		err = s.saveUploads()
	}
	s.mu.Unlock()
	if !live || err != nil {
		return "", "", "", errors.New("upload no longer active")
	}
	buffer := make([]byte, uploadInitialChunkSize)
	for offset := int64(0); offset < a.Size; {
		count := int64(len(buffer))
		if count > a.Size-offset {
			count = a.Size - offset
		}
		n, err := io.ReadFull(f, buffer[:count])
		if err != nil {
			return "", "", "", err
		}
		written, err := rt.rpc.MFSetData(handle, buffer[:n], offset)
		if err != nil {
			return "", "", "", err
		}
		if written != n {
			return "", "", "", io.ErrShortWrite
		}
		offset += int64(n)
	}
	if actual, err := rt.rpc.MFGetSize(handle); err != nil || actual != a.Size {
		return "", "", "", errors.New("imported size mismatch")
	}
	closed = true
	if err := rt.rpc.MMClose(handle); err != nil {
		return "", "", "", err
	}
	if _, err := rt.rpc.MMBackup(sid, scratch, "upload", "delref=false"); err != nil {
		return "", "", "", err
	}
	source = mimeiURL(scratch, "last", "/")
	stat, err := rt.rpc.FilesStat(sid, source)
	if err != nil {
		return "", "", "", err
	}
	fields, _ := normalize(stat).(map[string]any)
	if cid = str(fields, "hash"); cid == "" {
		cid = str(fields, "Hash")
	}
	if cid == "" {
		return "", "", "", errors.New("missing imported content id")
	}
	return source, scratch, cid, nil
}

// redactTarget removes an upload's path and name from a logged cause.
func redactTarget(reason, target string) string {
	for _, private := range []string{target, parentPath(target), baseName(target)} {
		if private != "" && private != "/" {
			reason = strings.ReplaceAll(reason, private, "<path>")
		}
	}
	return reason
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
		if a.Local && a.Accepted && !a.Complete && a.Failed == "" && a.UserID == uid && a.Area == area && (a.Target == path || strings.HasPrefix(a.Target, path+"/")) {
			return true
		}
	}
	return false
}

// ingressWaitLimit bounds how long a batch defers to incoming transfers.
// Waiting for a quiet phone without a limit let a device that uploads
// continuously starve conversion, so nothing it sent was ever committed.
const ingressWaitLimit = 2 * time.Minute

// Incoming bytes take priority: start a batch once the phone has stopped
// sending for 15 seconds, or after limit, whichever comes first. It returns
// false if the upload no longer needs converting. No service mutex or drive
// gate is held while waiting.
func (s *service) waitForIngressIdle(id string, limit time.Duration) bool {
	deadline := time.Now().Add(limit)
	for {
		s.mu.Lock()
		a, ok := s.uploads[id]
		stopped := s.fatal || !ok || !a.Accepted || a.Complete || a.Failed != ""
		idle := time.Since(s.lastIngress) >= 15*time.Second
		s.mu.Unlock()
		if stopped {
			return false
		}
		if idle || time.Now().After(deadline) {
			return true
		}
		time.Sleep(time.Second)
	}
}
