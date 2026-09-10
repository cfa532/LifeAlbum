package main

import "fmt"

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
	uploadMinChunkSize     = 256 * 1024
	uploadInitialChunkSize = 1 * 1024 * 1024
	uploadMaxChunkSize     = 4 * 1024 * 1024
)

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
	handle := values["upload_id"]
	declared := parseInt64(values["size"], -1)
	scratch := values["scratch_mid"]
	if handle == "" || declared < 0 || !validMID(scratch) {
		return nil, fmt.Errorf("lifedrive.request.invalid_completion")
	}
	target, err := normalizeObjectPath(values["target_path"])
	if err != nil {
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	actual, err := rt.rpc.MFGetSize(handle)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	// What arrived has to be what was promised before any of it reaches the
	// drive, or a truncated transfer commits as a whole file.
	if actual != declared {
		return nil, fmt.Errorf("lifedrive.upload.size_mismatch")
	}
	expected := values["expected_content_id"]
	if expected != "" {
		// Every household mutation holds the service's per-drive gate. Rebuild
		// private staging from last, then compare the expected immutable content
		// before changing anything. Readers see last until the single CID commit.
		if err := rt.resetUploadStage(sid, u); err != nil {
			return nil, fmt.Errorf("lifedrive.upload.complete_failed")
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
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	targetWork := workPath(u, target)
	if _, err := rt.rpc.FilesStat(sid, targetWork); err == nil && expected == "" {
		return nil, fmt.Errorf("lifedrive.file.already_exists")
	}
	_ = rt.rpc.MMClose(handle)
	if _, err := rt.rpc.MMBackup(sid, scratch, "upload", "delref=false"); err != nil {
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	if expected != "" {
		if err := rt.rpc.FilesRm(sid, targetWork, false, false); err != nil {
			return nil, fmt.Errorf("lifedrive.upload.complete_failed")
		}
	}
	if err := rt.rpc.FilesCopy(sid, mimeiURL(scratch, "last", "/"), targetWork, false); err != nil {
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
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
		rt.rollback(sid, u, func() { _ = rt.rpc.FilesRm(sid, targetWork, true, false) })
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	version, err := rt.rpc.MFSetCid(sid, u.DriveMID, rootCID)
	if err != nil {
		rt.rollback(sid, u, func() { _ = rt.rpc.FilesRm(sid, targetWork, true, false) })
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	// Read the committed tree back before reporting the file as stored.
	if _, err := rt.rpc.FilesStat(sid, mimeiURL(u.DriveMID, "last", target)); err != nil {
		return nil, fmt.Errorf("lifedrive.upload.complete_failed")
	}
	// The copy in the drive is content addressed, so releasing the staging
	// version leaves it intact and reclaims the duplicate reference.
	if _, err := rt.rpc.MMDelVers(sid, scratch); err != nil {
		// An unreleased staging object costs space, not correctness, and the
		// file is already committed.
		_ = err
	}
	mediaType := values["mime_type"]
	if mediaType == "" || len(mediaType) > 128 {
		mediaType = mediaTypeOf(target, kindOf(target, false, values["kind"]))
	}
	name := baseName(target)
	if kindOf(name, false, values["kind"]) == "video" {
		// Prepare the shared derivative without delaying upload completion.
		// Only immutable authority fields cross into the background task.
		owner := user{DriveMID: u.DriveMID}
		go func() { _, _ = rt.videoPoster(sid, &owner, map[string]string{"path": target}) }()
	}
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
	committed := mimeiURL(u.DriveMID, "last", "/")
	if _, err := rt.rpc.FilesStat(sid, committed); err != nil {
		return err
	}
	if _, err := rt.rpc.FilesStat(sid, workRoot(u)); err == nil {
		if err := rt.rpc.FilesRm(sid, workRoot(u), true, false); err != nil {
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
		_, _ = rt.rpc.MMDelVers(sid, scratch)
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
