package main

import (
	"fmt"
	"strings"
)

// Drive mutations, served without re-entering the interpreter.
//
// This is the other half of native_reads.go, and leaving it undone is what kept
// "LifeDrive did not respond" alive after the reads were fixed. A write arrived
// as household_request, which occupies Leither's interpreter for as long as it
// waits on this service; the service then asked the interpreter to run
// folder_create, which could not start until the request waiting for it
// finished. Measured on minipc: three nested calls resolved at 10:12:19, 10:12:33
// and 10:12:50, and none of them ran until 10:13:04 -- forty-five seconds in
// which nothing else could run either, so unrelated screens timed out behind a
// folder that would not create.
//
// Mutations work on a staging tree in Leither's own file system at
// /lifedrive-work/<drive mid>, exactly as the MApp's versions do. FilesFlush
// turns that tree into a CID and MFSetCid commits it and advances the version.
// MMBackup must not follow: it snapshots the MiMei's own cur content and would
// overwrite the CID just set, committing an empty tree.
//
// These are ports, not rewrites. The browser still calls the MApp's copies, so
// the two have to agree on paths, ordering, error codes and rollback.

func (rt *runtime) nativeWrite(u *user, entry string, values map[string]string, chunk []byte) (map[string]any, bool, error) {
	switch entry {
	case "folder_create", "object_move", "object_copy", "object_trash", "trash_restore", "object_purge",
		"storage_get", "storage_set_limit", "upload_begin", "upload_write", "upload_complete", "upload_abort":
	default:
		return nil, false, nil
	}
	if u.State != "active" || u.DriveMID == "" {
		return nil, false, nil
	}
	// Same reasoning as the reads: a session Leither has forgotten fails the
	// storage call rather than reporting an authorization error, and only a
	// cached one is worth a second attempt.
	rt.sessionsMu.Lock()
	_, reused := rt.sessions[u.ID]
	rt.sessionsMu.Unlock()
	result, handled, err := rt.writeOnce(u, entry, values, chunk)
	if err != nil && handled && reused && err != errUploadFinalization {
		rt.forget(u)
		result, handled, err = rt.writeOnce(u, entry, values, chunk)
	}
	return result, handled, err
}

func (rt *runtime) writeOnce(u *user, entry string, values map[string]string, chunk []byte) (map[string]any, bool, error) {
	// Polling must not open/reset a MiMei while its background finalization
	// holds a storage lock. Authority and scratch identity were checked upstream.
	if entry == "upload_complete" && values["defer_finalize"] == "1" && rt.uploadBackupPending(values["scratch_mid"]) {
		return map[string]any{"state": "finalizing"}, true, nil
	}
	sid, err := rt.login(u)
	if err != nil {
		return nil, true, err
	}
	if entry == "upload_complete" && values["defer_finalize"] == "1" && !rt.uploadBackupReady(values["scratch_mid"]) {
		result, err := rt.startDeferredUpload(sid, values)
		return result, true, err
	}
	switch entry {
	case "folder_create", "object_move", "object_copy", "object_trash", "trash_restore", "object_purge", "upload_complete":
		// A failed/ambiguous earlier mutation must never contaminate a later
		// commit. The service holds the drive gate across this reconstruction.
		if err := rt.resetUploadStage(sid, u); err != nil {
			return nil, true, fmt.Errorf("lifedrive.drive.staging_unavailable")
		}
	}
	switch entry {
	case "upload_begin", "upload_write", "upload_complete", "upload_abort":
		result, err := rt.uploadEntry(sid, u, entry, values, chunk)
		return result, true, err
	case "storage_get":
		result, err := rt.storageGet(sid)
		return result, true, err
	case "storage_set_limit":
		result, err := rt.storageSetLimit(sid, values)
		return result, true, err
	case "folder_create":
		result, err := rt.folderCreate(sid, u, values)
		return result, true, err
	case "object_move":
		result, err := rt.moveOrCopy(sid, u, values, false)
		return result, true, err
	case "object_copy":
		result, err := rt.moveOrCopy(sid, u, values, true)
		return result, true, err
	case "object_trash":
		result, err := rt.objectTrash(sid, u, values)
		return result, true, err
	case "trash_restore":
		result, err := rt.trashRestore(sid, u, values)
		return result, true, err
	case "object_purge":
		result, err := rt.objectPurge(sid, u, values)
		return result, true, err
	}
	return nil, false, nil
}

func workRoot(u *user) string           { return "/lifedrive-work/" + u.DriveMID }
func workPath(u *user, p string) string { return workRoot(u) + p }

// commit turns the staging tree into a committed version of the drive.
func (rt *runtime) commit(sid string, u *user) (string, error) {
	cid, err := rt.rpc.FilesFlush(sid, workRoot(u))
	if err != nil {
		return "", err
	}
	return rt.rpc.MFSetCid(sid, u.DriveMID, cid)
}

// rollback undoes staging after a failed commit, and re-flushes so the staging
// tree matches what was committed rather than what was attempted.
func (rt *runtime) rollback(sid string, u *user, undo func()) {
	undo()
	_, _ = rt.rpc.FilesFlush(sid, workRoot(u))
}

func (rt *runtime) ensureDirectory(sid, path string) ([]string, error) {
	parts, err := splitCleanPath(path)
	if err != nil {
		return nil, err
	}
	created := []string{}
	current := ""
	for _, part := range parts {
		parent := current
		if parent == "" {
			parent = "/"
		}
		current += "/" + part
		if exists, err := rt.childExists(sid, parent, part); err == nil && exists {
			continue
		}
		if err := rt.rpc.FilesMkdir(sid, current, false); err != nil {
			if exists, listErr := rt.childExists(sid, parent, part); listErr != nil || !exists {
				return created, err
			}
			continue
		}
		created = append(created, current)
	}
	return created, nil
}

// childExists reports whether dir holds an entry called name. It lists dir
// rather than calling FilesStat on the entry: FilesStat on a directory walks
// its whole subtree to total the size, which took over 45 seconds on a
// 12,210-block drive, and these callers only need to know that it exists.
func (rt *runtime) childExists(sid, dir, name string) (bool, error) {
	links, err := rt.rpc.FilesLs(sid, dir)
	if err != nil {
		return false, err
	}
	for _, link := range links {
		if link.Name == name {
			return true, nil
		}
	}
	return false, nil
}

func (rt *runtime) folderCreate(sid string, u *user, values map[string]string) (map[string]any, error) {
	name := cleanName(values["name"])
	if name == "" {
		return nil, fmt.Errorf("lifedrive.request.invalid_folder")
	}
	parent, err := normalizeDirectory(values["parent_path"])
	if err != nil {
		return nil, fmt.Errorf("lifedrive.request.invalid_folder")
	}
	path := joinPath(parent, name)
	created, err := rt.ensureDirectory(sid, workPath(u, path))
	if err != nil {
		if len(created) > 0 {
			rt.rollback(sid, u, func() { _ = rt.rpc.FilesRm(sid, created[0], true, false) })
		}
		return nil, fmt.Errorf("lifedrive.folder.create_failed")
	}
	// Committed whichever way ensureDirectory went. Committing only on a fresh
	// directory meant a mkdir whose commit never landed stayed staged and absent
	// from the drive, and every retry then reported success while changing
	// nothing.
	version, err := rt.commit(sid, u)
	if err != nil {
		if len(created) > 0 {
			rt.rollback(sid, u, func() { _ = rt.rpc.FilesRm(sid, created[0], true, false) })
		}
		return nil, fmt.Errorf("lifedrive.folder.create_failed")
	}
	return map[string]any{
		"drive_mid": u.DriveMID, "version": version, "changed": len(created) > 0,
		"object": map[string]any{
			"object_id": path, "path": path, "kind": "folder", "display_name": name,
			"parent_id": parentID(path), "parent_path": parentID(path), "media_type": "inode/directory",
			"plaintext_size": 0, "created_at": nil, "modified_at": nil,
		},
	}, nil
}

func (rt *runtime) moveOrCopy(sid string, u *user, values map[string]string, copying bool) (map[string]any, error) {
	failure := "lifedrive.object.move_failed"
	if copying {
		failure = "lifedrive.object.copy_failed"
	}
	source, err := normalizeObjectPath(values["source_path"])
	if err != nil {
		return nil, fmt.Errorf("%s", failure)
	}
	destinationParent, err := normalizeDirectory(values["destination_parent"])
	if err != nil {
		return nil, fmt.Errorf("%s", failure)
	}
	nameValue := values["name"]
	if nameValue == "" && !copying {
		nameValue = baseName(source)
	}
	name := cleanName(nameValue)
	if name == "" {
		return nil, fmt.Errorf("%s", failure)
	}
	destination := joinPath(destinationParent, name)
	if !copying && destination == source {
		return map[string]any{"source_path": source, "destination_path": destination, "changed": false}, nil
	}
	// Moving a folder inside itself would detach the subtree from the drive.
	if values["source_mid"] == "" && values["source_cid"] == "" && (destinationParent == source || strings.HasPrefix(destinationParent, source+"/")) {
		return nil, fmt.Errorf("lifedrive.folder.cycle")
	}
	sourceWork, destinationWork := workPath(u, source), workPath(u, destination)
	// source_mid is injected only by the authenticated service, never a client.
	if copying && values["source_mid"] != "" {
		sourceWork = mimeiURL(values["source_mid"], "last", source)
	}
	if copying && values["source_cid"] != "" {
		if !validSharedCID(values["source_cid"]) {
			return nil, fmt.Errorf("invalid copy source")
		}
		sourceWork = "ipfs/" + values["source_cid"]
	}
	if _, err := rt.rpc.FilesStat(sid, sourceWork); err != nil {
		return nil, fmt.Errorf("%s", failure)
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, destinationParent)); err != nil {
		return nil, fmt.Errorf("%s", failure)
	}
	if _, err := rt.rpc.FilesStat(sid, destinationWork); err == nil {
		return nil, fmt.Errorf("lifedrive.file.already_exists")
	}
	if copying {
		err = rt.rpc.FilesCopy(sid, sourceWork, destinationWork, false)
	} else {
		err = rt.rpc.FilesMv(sid, sourceWork, destinationWork, false)
	}
	if err != nil {
		return nil, fmt.Errorf("%s", failure)
	}
	version, err := rt.commit(sid, u)
	if err != nil {
		rt.rollback(sid, u, func() {
			if copying {
				_ = rt.rpc.FilesRm(sid, destinationWork, true, false)
			} else {
				_ = rt.rpc.FilesMv(sid, destinationWork, sourceWork, false)
			}
		})
		return nil, fmt.Errorf("%s", failure)
	}
	if copying {
		from, sourceErr := rt.rpc.FilesStat(sid, sourceWork)
		to, destinationErr := rt.rpc.FilesStat(sid, mimeiURL(u.DriveMID, "last", destination))
		if sourceErr != nil || destinationErr != nil || statHash(from) == "" || statHash(from) != statHash(to) {
			return nil, fmt.Errorf("lifedrive.object.copy_verification_failed")
		}
	}
	data := map[string]any{
		"drive_mid": u.DriveMID, "version": version, "source_path": source, "destination_path": destination,
	}
	if !copying {
		data["changed"] = true
	}
	return data, nil
}

func (rt *runtime) objectTrash(sid string, u *user, values map[string]string) (map[string]any, error) {
	value := values["path"]
	if value == "" {
		value = values["object_id"]
	}
	source, err := normalizeObjectPath(value)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.object.trash_failed")
	}
	trashPath := trashRoot + "/" + percentEncode(source)
	if _, err := rt.rpc.FilesStat(sid, workPath(u, trashRoot)); err != nil {
		if err := rt.rpc.FilesMkdir(sid, workPath(u, trashRoot), false); err != nil {
			return nil, fmt.Errorf("lifedrive.object.trash_failed")
		}
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, source)); err != nil {
		return nil, fmt.Errorf("lifedrive.object.trash_failed")
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, trashPath)); err == nil {
		return nil, fmt.Errorf("lifedrive.trash.already_contains_path")
	}
	if err := rt.rpc.FilesMv(sid, workPath(u, source), workPath(u, trashPath), false); err != nil {
		return nil, fmt.Errorf("lifedrive.object.trash_failed")
	}
	version, err := rt.commit(sid, u)
	if err != nil {
		rt.rollback(sid, u, func() {
			_ = rt.rpc.FilesMv(sid, workPath(u, trashPath), workPath(u, source), false)
		})
		return nil, fmt.Errorf("lifedrive.object.trash_failed")
	}
	// Read the committed tree back: a commit that reported success but did not
	// land would otherwise be reported as a deletion that never happened.
	if _, err := rt.rpc.FilesStat(sid, mimeiURL(u.DriveMID, "last", trashPath)); err != nil {
		return nil, fmt.Errorf("lifedrive.object.trash_failed")
	}
	return map[string]any{
		"drive_mid": u.DriveMID, "version": version, "original_path": source, "trash_path": trashPath,
	}, nil
}

func (rt *runtime) trashRestore(sid string, u *user, values map[string]string) (map[string]any, error) {
	trashPath, original, err := normalizeTrashPath(values["trash_path"])
	if err != nil {
		return nil, fmt.Errorf("lifedrive.trash.restore_failed")
	}
	parent := values["destination_parent"]
	if parent == "" {
		parent = parentPath(original)
	}
	destinationParent, err := normalizeDirectory(parent)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.trash.restore_failed")
	}
	nameValue := values["name"]
	if nameValue == "" {
		nameValue = baseName(original)
	}
	name := cleanName(nameValue)
	if name == "" {
		return nil, fmt.Errorf("lifedrive.trash.restore_failed")
	}
	destination := joinPath(destinationParent, name)
	if _, err := rt.rpc.FilesStat(sid, workPath(u, trashPath)); err != nil {
		return nil, fmt.Errorf("lifedrive.trash.restore_failed")
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, destinationParent)); err != nil {
		return nil, fmt.Errorf("lifedrive.trash.restore_failed")
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, destination)); err == nil {
		return nil, fmt.Errorf("lifedrive.file.already_exists")
	}
	if err := rt.rpc.FilesMv(sid, workPath(u, trashPath), workPath(u, destination), false); err != nil {
		return nil, fmt.Errorf("lifedrive.trash.restore_failed")
	}
	version, err := rt.commit(sid, u)
	if err != nil {
		rt.rollback(sid, u, func() {
			_ = rt.rpc.FilesMv(sid, workPath(u, destination), workPath(u, trashPath), false)
		})
		return nil, fmt.Errorf("lifedrive.trash.restore_failed")
	}
	return map[string]any{
		"drive_mid": u.DriveMID, "version": version, "original_path": original, "destination_path": destination,
	}, nil
}

func (rt *runtime) objectPurge(sid string, u *user, values map[string]string) (map[string]any, error) {
	trashPath, _, err := normalizeTrashPath(values["trash_path"])
	if err != nil {
		return nil, fmt.Errorf("lifedrive.object.purge_failed")
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, trashPath)); err != nil {
		return nil, fmt.Errorf("lifedrive.object.purge_failed")
	}
	// Nothing to roll back to: the bytes are gone from staging either way, so a
	// failed commit is reported rather than undone.
	if err := rt.rpc.FilesRm(sid, workPath(u, trashPath), true, false); err != nil {
		return nil, fmt.Errorf("lifedrive.object.purge_failed")
	}
	version, err := rt.commit(sid, u)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.object.purge_failed")
	}
	return map[string]any{
		"drive_mid": u.DriveMID, "version": version, "trash_path": trashPath, "purged": true,
	}, nil
}

func cleanName(value string) string {
	value = strings.TrimSpace(value)
	if len(value) > 255 {
		value = value[:255]
	}
	if value == "" || value == "." || value == ".." || reservedRootName(value) ||
		strings.Contains(value, "/") || strings.Contains(value, "\\") || strings.Contains(value, "\x00") {
		return ""
	}
	return value
}

func percentEncode(value string) string {
	const hex = "0123456789ABCDEF"
	var builder strings.Builder
	for index := 0; index < len(value); index++ {
		char := value[index]
		if (char >= 'a' && char <= 'z') || (char >= 'A' && char <= 'Z') || (char >= '0' && char <= '9') ||
			strings.ContainsRune("-_.!~*'()", rune(char)) {
			builder.WriteByte(char)
		} else {
			builder.WriteByte('%')
			builder.WriteByte(hex[char>>4])
			builder.WriteByte(hex[char&15])
		}
	}
	return builder.String()
}

// normalizeTrashPath accepts only the encoded form trashing produces, and
// returns the trash path together with the original path it was made from.
func normalizeTrashPath(value string) (string, string, error) {
	if strings.Contains(value, "\x00") || strings.Contains(value, "\\") {
		return "", "", fmt.Errorf("invalid trash path")
	}
	parts, err := splitCleanPath(value)
	if err != nil || len(parts) != 2 || parts[0] != ".lifedrive-trash" {
		return "", "", fmt.Errorf("invalid trash path")
	}
	if shareToken(parts[1]) || compactCatalogID(parts[1]) {
		return "/" + strings.Join(parts, "/"), "/" + parts[1], nil
	}
	original, err := percentDecode(parts[1])
	if err != nil || !strings.HasPrefix(original, "/") {
		return "", "", fmt.Errorf("invalid trash path")
	}
	if _, err := normalizeObjectPath(original); err != nil {
		return "", "", fmt.Errorf("invalid trash path")
	}
	return "/" + strings.Join(parts, "/"), original, nil
}

func statHash(value any) string {
	fields, _ := normalize(value).(map[string]any)
	if hash := str(fields, "hash"); hash != "" {
		return hash
	}
	return str(fields, "Hash")
}
