package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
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
		"storage_get", "upload_begin", "upload_write", "upload_complete", "upload_abort":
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
	if err != nil && handled && reused {
		rt.forget(u)
		result, handled, err = rt.writeOnce(u, entry, values, chunk)
	}
	return result, handled, err
}

func (rt *runtime) writeOnce(u *user, entry string, values map[string]string, chunk []byte) (map[string]any, bool, error) {
	sid, err := rt.login(u)
	if err != nil {
		return nil, true, err
	}
	switch entry {
	case "upload_begin", "upload_write", "upload_complete", "upload_abort":
		result, err := rt.uploadEntry(sid, u, entry, values, chunk)
		return result, true, err
	case "storage_get":
		result, err := rt.storageGet(sid)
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
		current += "/" + part
		if _, err := rt.rpc.FilesStat(sid, current); err == nil {
			continue
		}
		if err := rt.rpc.FilesMkdir(sid, current, false); err != nil {
			if _, statErr := rt.rpc.FilesStat(sid, current); statErr != nil {
				return created, err
			}
			continue
		}
		created = append(created, current)
	}
	return created, nil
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
	if destinationParent == source || strings.HasPrefix(destinationParent, source+"/") {
		return nil, fmt.Errorf("lifedrive.folder.cycle")
	}
	sourceWork, destinationWork := workPath(u, source), workPath(u, destination)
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

// Settings asks for this the moment it opens, and it is the reason the device
// list looked broken: it was the one remaining entry on the path to My devices
// that still went back through the interpreter, so it deadlocked for its full
// timeout and everything behind it -- devices.list included -- waited.
//
// Nothing here needs the MApp. The configured maximum is a file beside the
// running Leither service, and usage is a native call.
func (rt *runtime) storageGet(sid string) (map[string]any, error) {
	configured, configuredBytes, err := rt.storageMax()
	if err != nil {
		return nil, fmt.Errorf("lifedrive.storage.configuration_unavailable")
	}
	result := map[string]any{
		"storage_max": configured, "storage_max_bytes": configuredBytes,
		"storage_max_gb":  configuredBytes / decimalGigabyte,
		"usage_available": false, "restart_required": false,
		"data_distribution": "private-local", "published": false, "provider_advertised": false,
	}
	stat, err := rt.rpc.RepoStat(sid)
	if err != nil {
		// Usage is decoration; the configured maximum is the answer.
		return result, nil
	}
	values, ok := normalize(stat).(map[string]any)
	if !ok {
		return result, nil
	}
	result["used_bytes"] = number(values["RepoSize"])
	result["object_count"] = number(values["NumObjects"])
	result["usage_available"] = true
	if reported := number(values["StorageMax"]); reported > 0 && uint64(reported) != configuredBytes {
		result["restart_required"] = true
	}
	return result, nil
}

const decimalGigabyte = uint64(1000 * 1000 * 1000)

// storageMax reads Leither's own datastore configuration, which sits beside the
// service this one was installed next to.
func (rt *runtime) storageMax() (string, uint64, error) {
	data, err := os.ReadFile(filepath.Join(rt.cfg.LeitherRoot, "ds", "config"))
	if err != nil {
		return "", 0, err
	}
	var config struct {
		Datastore struct {
			StorageMax string `json:"StorageMax"`
		} `json:"Datastore"`
	}
	if err := json.Unmarshal(data, &config); err != nil {
		return "", 0, err
	}
	configured := strings.TrimSpace(config.Datastore.StorageMax)
	amount, err := parseStorageSize(configured)
	if err != nil {
		return "", 0, err
	}
	return configured, amount, nil
}

func parseStorageSize(value string) (uint64, error) {
	upper := strings.ToUpper(strings.TrimSpace(value))
	units := []struct {
		suffix string
		factor uint64
	}{
		{"TIB", 1024 * 1024 * 1024 * 1024}, {"GIB", 1024 * 1024 * 1024},
		{"MIB", 1024 * 1024}, {"KIB", 1024}, {"TB", 1000 * 1000 * 1000 * 1000},
		{"GB", decimalGigabyte}, {"MB", 1000 * 1000}, {"KB", 1000}, {"B", 1},
	}
	for _, unit := range units {
		if !strings.HasSuffix(upper, unit.suffix) {
			continue
		}
		number := strings.TrimSpace(strings.TrimSuffix(upper, unit.suffix))
		amount, err := strconv.ParseUint(number, 10, 64)
		if err != nil || amount == 0 || amount > ^uint64(0)/unit.factor {
			return 0, fmt.Errorf("invalid Leither StorageMax value")
		}
		return amount * unit.factor, nil
	}
	return 0, fmt.Errorf("unsupported Leither StorageMax unit")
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
	original, err := percentDecode(parts[1])
	if err != nil || !strings.HasPrefix(original, "/") {
		return "", "", fmt.Errorf("invalid trash path")
	}
	if _, err := normalizeObjectPath(original); err != nil {
		return "", "", fmt.Errorf("invalid trash path")
	}
	return "/" + strings.Join(parts, "/"), original, nil
}
