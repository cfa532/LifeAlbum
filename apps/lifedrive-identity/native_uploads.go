package main

import (
	"fmt"
	"log"
	"strings"
	"time"
)

// Slow-phase diagnostics contain no file names, handles, identities or content.
func uploadPhase(name string) func() {
	started := time.Now()
	return func() {
		if elapsed := time.Since(started); elapsed >= 250*time.Millisecond {
			log.Printf("LifeDrive upload phase=%s duration_ms=%d", name, elapsed.Milliseconds())
		}
	}
}

// Uploads, served without re-entering the interpreter.
//
// The last of the write path, and the same deadlock as the rest: a chunk
// arrived as household_request, which holds Leither's interpreter while it waits
// on this service, and the service then asked the interpreter to run
// upload_write. A phone sending a large file made that trade on every chunk.
//
// Bytes stage in a MiMei this user's own authority creates, not in node scratch:
// MFOpenTempFile is author-only and refuses both the caller's session and the
// anonymous one, and an application published once cannot assume an author
// session exists on the node running it. The staged object is committed with
// MMBackup -- correct here, because MFSetData writes cur and only a backup makes
// last resolve -- and then copied into the drive, which commits with MFSetCid
// instead. Adding MMBackup to the drive commit would overwrite the tree it just
// set.
const (
	uploadScratchExt       = "lifedrive.upload-scratch/v1"
	fileType               = byte(1)
	databaseType           = byte(2)
	uploadMinChunkSize     = 256 * 1024
	uploadInitialChunkSize = 1 * 1024 * 1024
	uploadMaxChunkSize     = 4 * 1024 * 1024
	// What a binary_chunks client may send in one request. Advertised separately
	// from max_chunk_size, which stays 4 MiB for clients that put the chunk in
	// base64 inside the packet: some have no upper clamp of their own and would
	// otherwise grow past the request limit.
	binaryChunkMaxSize = 16 * 1024 * 1024
)

type uploadBackupJob struct {
	done chan struct{}
	err  error
}

var errUploadFinalization = fmt.Errorf("lifedrive.upload.finalize_failed")

func (rt *runtime) uploadBackupPending(scratch string) bool {
	rt.uploadBackupsMu.Lock()
	defer rt.uploadBackupsMu.Unlock()
	if job := rt.uploadBackups[scratch]; job != nil {
		select {
		case <-job.done:
			return false
		default:
			return true
		}
	}
	return false
}

func (rt *runtime) uploadBackupReady(scratch string) bool {
	rt.uploadBackupsMu.Lock()
	defer rt.uploadBackupsMu.Unlock()
	if job := rt.uploadBackups[scratch]; job != nil {
		select {
		case <-job.done:
			return true
		default:
			return false
		}
	}
	return false
}

// Starting immutable scratch finalization does not edit the drive tree. Avoid
// resetting/copying that tree until the job is ready to publish its result.
func (rt *runtime) startDeferredUpload(sid string, values map[string]string) (map[string]any, error) {
	scratch := values["scratch_mid"]
	handle := values["upload_id"]
	declared := parseInt64(values["size"], -1)
	if !validMID(scratch) || handle == "" || declared < 0 {
		return nil, fmt.Errorf("lifedrive.request.invalid_completion")
	}
	actual, err := rt.rpc.MFGetSize(handle)
	if err != nil {
		handle, err = rt.rpc.MMOpen(sid, scratch, "cur")
		if err != nil || handle == "" {
			return nil, fmt.Errorf("lifedrive.upload.complete_failed")
		}
		defer func() { _ = rt.rpc.MMClose(handle) }()
		actual, err = rt.rpc.MFGetSize(handle)
	}
	if err != nil {
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	if actual != declared {
		return nil, fmt.Errorf("lifedrive.upload.size_mismatch")
	}
	_ = rt.rpc.MMClose(handle)
	if _, err := rt.prepareUploadBackup(sid, scratch); err != nil {
		return nil, errUploadFinalization
	}
	return map[string]any{"state": "finalizing"}, nil
}

// Clients that support polling need not hold Leither's interpreter entry open
// while a large immutable upload is finalized. Only the server-owned scratch
// object is changed here; publication still happens under the drive gate.
func (rt *runtime) prepareUploadBackup(sid, scratch string) (bool, error) {
	rt.uploadBackupsMu.Lock()
	defer rt.uploadBackupsMu.Unlock()
	if rt.uploadBackups == nil {
		rt.uploadBackups = map[string]*uploadBackupJob{}
	}
	if job := rt.uploadBackups[scratch]; job != nil {
		select {
		case <-job.done:
			if job.err != nil {
				delete(rt.uploadBackups, scratch)
			}
			return false, job.err
		default:
			return true, nil
		}
	}
	job := &uploadBackupJob{done: make(chan struct{})}
	rt.uploadBackups[scratch] = job
	go func() {
		defer uploadPhase("scratch_finalize")()
		_, job.err = rt.rpc.MMBackup(sid, scratch, "upload", "delref=false")
		close(job.done)
	}()
	return true, nil
}

func (rt *runtime) removeUploadBackup(scratch string) *uploadBackupJob {
	rt.uploadBackupsMu.Lock()
	defer rt.uploadBackupsMu.Unlock()
	job := rt.uploadBackups[scratch]
	delete(rt.uploadBackups, scratch)
	return job
}

func (rt *runtime) uploadEntry(sid string, u *user, entry string, values map[string]string, chunk []byte) (map[string]any, error) {
	switch entry {
	case "upload_begin":
		return rt.uploadBegin(sid, u, values)
	case "upload_write":
		return rt.uploadWrite(values, chunk)
	case "upload_complete":
		return rt.uploadComplete(sid, u, values)
	case "upload_abort":
		return rt.uploadAbort(sid, values)
	}
	return nil, fmt.Errorf("unsupported upload operation")
}

func (rt *runtime) uploadBegin(sid string, u *user, values map[string]string) (map[string]any, error) {
	defer uploadPhase("begin")()
	name := cleanName(values["name"])
	size := parseInt64(values["size"], -1)
	// The token marks the staging MiMei, which is what stops two uploads running
	// at once from sharing one staging object.
	token := values["upload_token"]
	if name == "" || size < 0 || !validToken(token) {
		return nil, fmt.Errorf("lifedrive.request.invalid_upload")
	}
	parent, err := normalizeDirectory(values["parent_path"])
	if err != nil {
		return nil, fmt.Errorf("lifedrive.request.invalid_upload")
	}
	scratch, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, uploadScratchExt, token, fileType, rt.cfg.PrivateRight)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.upload.begin_failed")
	}
	handle, err := rt.rpc.MMOpen(sid, scratch, "cur")
	if err != nil || handle == "" {
		return nil, fmt.Errorf("lifedrive.upload.begin_failed")
	}
	return map[string]any{
		"upload_id": handle, "scratch_mid": scratch, "drive_mid": u.DriveMID, "parent_path": parent,
		"target_path": joinPath(parent, name),
		"chunk_size":  uploadInitialChunkSize, "min_chunk_size": uploadMinChunkSize,
		"max_chunk_size": uploadMaxChunkSize, "expires_in_seconds": 1800,
	}, nil
}

func (rt *runtime) uploadWrite(values map[string]string, chunk []byte) (map[string]any, error) {
	defer uploadPhase("write")()
	handle := values["upload_id"]
	offset := parseInt64(values["offset"], -1)
	if handle == "" || offset < 0 || len(chunk) == 0 || len(chunk) > uploadMaxChunkSize {
		return nil, fmt.Errorf("lifedrive.request.invalid_chunk")
	}
	count, err := rt.rpc.MFSetData(handle, chunk, offset)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.upload.write_failed")
	}
	return map[string]any{
		"upload_id": handle, "offset": offset, "received": count, "next_offset": offset + int64(count),
	}, nil
}

func (rt *runtime) uploadComplete(sid string, u *user, values map[string]string) (map[string]any, error) {
	defer uploadPhase("complete_request")()
	handle := values["upload_id"]
	declared := parseInt64(values["size"], -1)
	scratch := values["scratch_mid"]
	if handle == "" || declared < 0 || !validMID(scratch) {
		return nil, fmt.Errorf("lifedrive.request.invalid_completion")
	}
	_, err := uploadTargetPath(values["target_path"])
	if err != nil {
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	actual, err := rt.rpc.MFGetSize(handle)
	if err != nil {
		// A previous completion closes the write handle before MMBackup and
		// publication. If either fails, the journal still holds that closed
		// handle. Reopen only its server-owned scratch object so retries can
		// finish without retransmitting a fully received video.
		handle, err = rt.rpc.MMOpen(sid, scratch, "cur")
		if err != nil || handle == "" {
			return nil, fmt.Errorf("lifedrive.upload.complete_failed")
		}
		defer func() { _ = rt.rpc.MMClose(handle) }()
		actual, err = rt.rpc.MFGetSize(handle)
		if err != nil {
			return nil, fmt.Errorf("lifedrive.upload.complete_failed")
		}
	}
	// What arrived has to be what was promised before any of it reaches the
	// drive, or a truncated transfer commits as a whole file.
	if actual != declared {
		return nil, fmt.Errorf("lifedrive.upload.size_mismatch")
	}
	return rt.publishUpload(sid, u, values, actual, false)
}

// Both the legacy transfer and the durable node queue publish through this
// commit boundary. Only the node worker can supply an already finalized file.
func (rt *runtime) publishUpload(sid string, u *user, values map[string]string, actual int64, finalized bool) (map[string]any, error) {
	target, err := uploadTargetPath(values["target_path"])
	if err != nil {
		return nil, publishFailed("target_path", err, values["target_path"], u.DriveMID, values["scratch_mid"])
	}
	scratch, handle := values["scratch_mid"], values["upload_id"]
	expected := values["expected_content_id"]
	if expected != "" {
		// Every household mutation holds the service's per-drive gate. Rebuild
		// private staging from last, then compare the expected immutable content
		// before changing anything. Readers see last until the single CID commit.
		if err := rt.resetUploadStage(sid, u); err != nil {
			return nil, publishFailed("reset_stage", err, target, u.DriveMID, scratch)
		}
		links, err := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", parentPath(target)))
		if err != nil {
			return nil, fmt.Errorf("lifedrive.upload.version_conflict")
		}
		matched := false
		for _, link := range links {
			if link.Name == baseName(target) && link.Type != 1 && link.Type != 5 && link.Hash == expected {
				matched = true
			}
		}
		if !matched {
			return nil, fmt.Errorf("lifedrive.upload.version_conflict")
		}
		// On failure (including an ambiguous commit response), reconstruct from
		// the actual committed root, never delete or restore a published path.
		defer func() { _ = rt.resetUploadStage(sid, u) }()
	}
	if _, err := rt.ensureDirectory(sid, workPath(u, parentPath(target))); err != nil {
		return nil, publishFailed("ensure_directory", err, target, u.DriveMID, scratch)
	}
	targetWork := workPath(u, target)
	if _, err := rt.rpc.FilesStat(sid, targetWork); err == nil && expected == "" {
		return nil, fmt.Errorf("lifedrive.file.already_exists")
	}
	if !finalized {
		_ = rt.rpc.MMClose(handle)
		if values["defer_finalize"] == "1" {
			pending, err := rt.prepareUploadBackup(sid, scratch)
			if err != nil {
				return nil, errUploadFinalization
			}
			if pending {
				return map[string]any{"state": "finalizing"}, nil
			}
		} else {
			if _, err := rt.rpc.MMBackup(sid, scratch, "upload", "delref=false"); err != nil {
				return nil, publishFailed("backup_scratch", err, target, u.DriveMID, scratch)
			}
		}
	}
	if expected != "" {
		if err := rt.removeUploadStage(sid, u, targetWork, false); err != nil {
			return nil, publishFailed("remove_stage", err, target, u.DriveMID, scratch)
		}
	}
	if err := rt.rpc.FilesCopy(sid, mimeiURL(scratch, "last", "/"), targetWork, false); err != nil {
		return nil, publishFailed("copy", err, target, u.DriveMID, scratch)
	}
	contentID := ""
	if stat, err := rt.rpc.FilesStat(sid, targetWork); err == nil {
		if fields, ok := normalize(stat).(map[string]any); ok {
			// FilesStat uses lower-case JSON keys; FilesLs uses typed Hash.
			contentID = str(fields, "hash")
			if contentID == "" {
				contentID = str(fields, "Hash")
			}
		}
	}
	rootCID, err := rt.rpc.FilesFlush(sid, workRoot(u))
	if err != nil {
		rt.rollback(sid, u, func() { _ = rt.removeUploadStage(sid, u, targetWork, true) })
		return nil, publishFailed("flush", err, target, u.DriveMID, scratch)
	}
	version, err := rt.rpc.MFSetCid(sid, u.DriveMID, rootCID)
	if err != nil {
		rt.rollback(sid, u, func() { _ = rt.removeUploadStage(sid, u, targetWork, true) })
		return nil, publishFailed("set_cid", err, target, u.DriveMID, scratch)
	}
	// Read the committed tree back before reporting the file as stored.
	if _, err := rt.rpc.FilesStat(sid, mimeiURL(u.DriveMID, "last", target)); err != nil {
		return nil, publishFailed("read_back", err, target, u.DriveMID, scratch)
	}
	// The copy in the drive is content addressed, so releasing the staging
	// version leaves it intact and reclaims the duplicate reference.
	cleanupFinished := uploadPhase("scratch_cleanup")
	if _, err := rt.rpc.MMDelVers(sid, scratch); err != nil {
		// An unreleased staging object costs space, not correctness, and the
		// file is already committed.
		_ = err
	}
	cleanupFinished()
	rt.removeUploadBackup(scratch)
	mediaType := values["mime_type"]
	if mediaType == "" || len(mediaType) > 128 {
		mediaType = mediaTypeOf(target, kindOf(target, false, values["kind"]))
	}
	name := baseName(target)
	// Clients derive previews from their local originals. Older clients can
	// still request video_poster on demand; do not decode every uploaded movie.

	return map[string]any{
		"drive_mid": u.DriveMID, "version": version, "storage_state": "committed",
		"object": map[string]any{
			"object_id": target, "path": target, "kind": kindOf(name, false, values["kind"]),
			"display_name": name, "parent_id": parentID(target), "parent_path": parentID(target),
			"media_type": mediaType, "plaintext_size": actual, "content_id": contentID,
			"created_at": nil, "modified_at": nil,
		},
	}, nil
}

// Only the unpublished working tree is replaced. Caller holds the drive gate.
func (rt *runtime) resetUploadStage(sid string, u *user) error {
	defer uploadPhase("tree_reset")()
	committed := mimeiURL(u.DriveMID, "last", "/")
	// Listings, not FilesStat: a directory stat walks the whole drive tree.
	// See childExists.
	if _, err := rt.rpc.FilesLs(sid, committed); err != nil {
		return err
	}
	if exists, err := rt.childExists(sid, parentPath(workRoot(u)), baseName(workRoot(u))); err == nil && exists {
		if err := rt.removeUploadStage(sid, u, workRoot(u), true); err != nil {
			return err
		}
	}
	return rt.rpc.FilesCopy(sid, committed, workRoot(u), false)
}

func (rt *runtime) uploadAbort(sid string, values map[string]string) (map[string]any, error) {
	handle := values["upload_id"]
	_ = rt.rpc.MMClose(handle)
	// An abandoned upload would otherwise leave its staging MiMei behind.
	if scratch := values["scratch_mid"]; validMID(scratch) {
		if job := rt.removeUploadBackup(scratch); job != nil {
			// Revocation/abort cannot race deletion against an in-flight backup.
			// It never publishes this job's result into the user's drive.
			go func() { <-job.done; _, _ = rt.rpc.MMDelVers(sid, scratch) }()
		} else {
			_, _ = rt.rpc.MMDelVers(sid, scratch)
		}
	}
	return map[string]any{"upload_id": handle, "state": "aborted"}, nil
}

func validToken(value string) bool {
	if len(value) < 22 || len(value) > 64 {
		return false
	}
	for _, character := range value {
		switch {
		case character >= 'A' && character <= 'Z':
		case character >= 'a' && character <= 'z':
		case character >= '0' && character <= '9':
		case character == '-' || character == '_':
		default:
			return false
		}
	}
	return true
}

func validMID(value string) bool {
	if len(value) < 8 || len(value) > 256 {
		return false
	}
	for _, char := range value {
		if !((char >= 'a' && char <= 'z') || (char >= 'A' && char <= 'Z') ||
			(char >= '0' && char <= '9') || char == '_' || char == '-') {
			return false
		}
	}
	return true
}

// publishFailed logs which publication step failed and why, then returns the
// unchanged client-facing code. Every step used to report the same code with
// the cause discarded, so a queue whose conversions kept failing could not be
// diagnosed. The target path, name and drive/scratch identifiers are removed
// from the logged cause.
func publishFailed(step string, err error, target string, identifiers ...string) error {
	reason := ""
	if err != nil {
		reason = err.Error()
	}
	for _, private := range []string{target, parentPath(target), baseName(target)} {
		if private != "" && private != "/" {
			reason = strings.ReplaceAll(reason, private, "<path>")
		}
	}
	for _, id := range identifiers {
		if id != "" {
			reason = strings.ReplaceAll(reason, id, "<id>")
		}
	}
	log.Printf("LifeDrive upload publish failed step=%s error=%q", step, reason)
	return fmt.Errorf("lifedrive.upload.complete_failed")
}
