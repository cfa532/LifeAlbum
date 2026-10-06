package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// Reads served without re-entering the interpreter.
//
// A household_request occupies ixgo for as long as it waits on this service, so
// the RunMApp this service made in reply needed ixgo a second time and queued
// behind the call that was waiting for it. Measured over minipc's last 4000
// dispatches, 6.9% waited five seconds or more between resolving and starting,
// the worst 117 seconds; the client saw "access_check timed out" and a retry
// worked because by then the interpreter was idle.
//
// Native MiMei RPC does not enter the interpreter, which is how provision()
// already reads a drive back. The entries here are the ones that read, and
// file_read is the one that matters: HouseholdFileProtocol fetches 512KB at a
// time, so playing one video was hundreds of nested interpreter entries.
//
// Writes are also served natively; see native_writes.go, native_uploads.go
// and native_storage.go for their commit and configuration paths.
//
// These reimplement the MApp's read entries, which the browser still calls, so
// the two must agree. They are ports rather than rewrites for that reason: same
// paths, same limits, same reserved names, same shape of reply.
const (
	maxItems     = 10000
	maxReadChunk = 524288
	trashRoot    = "/.lifedrive-trash"
	driveID      = "lifeDrive"
)

// nativeRead answers an entry from storage directly. The bool reports whether
// this entry is served here at all; false lets the caller try nativeWrite.
// Entries without a native handler are rejected without entering the MApp.
func (rt *runtime) nativeRead(u *user, entry string, values map[string]string) (map[string]any, bool, error) {
	switch entry {
	case "health", "access_check", "drive_open", "drive_list", "file_get_info", "file_read", "trash_list":
	default:
		return nil, false, nil
	}
	// A cached session can be dead without anything having said so -- Leither
	// forgets every session when it restarts, and these reads then fail with
	// whatever the storage call reports rather than an authorization error.
	// Going through RunMApp used to hide this: that path reads a code out of the
	// reply and drops the session when it says auth. Native reads have no such
	// reply to read, so a session Leither had already discarded kept being used
	// until it aged out of the cache, and every read failed until then.
	//
	// Only a session that came from the cache is worth a second attempt. One
	// just minted that still fails is not a session problem, and retrying it
	// would turn every genuinely missing file into two round trips.
	rt.sessionsMu.Lock()
	_, reused := rt.sessions[u.ID]
	rt.sessionsMu.Unlock()
	result, handled, err := rt.readOnce(u, entry, values)
	if err != nil && handled && reused {
		rt.forget(u)
		result, handled, err = rt.readOnce(u, entry, values)
	}
	return result, handled, err
}

func (rt *runtime) readOnce(u *user, entry string, values map[string]string) (map[string]any, bool, error) {
	// Answered before the session and the drive are resolved, because it needs
	// neither, and a phone asks for it while its drive is still opening.
	if entry == "health" {
		return rt.health(), true, nil
	}
	// Authority comes from the service's own state, never from the request: the
	// caller cannot name a drive, a user or a session. The MApp's authorize()
	// resolves the same values from c.household for household mode.
	sid, err := rt.login(u)
	if err != nil {
		return nil, true, err
	}
	if u.DriveMID == "" {
		return nil, true, fmt.Errorf("user has no drive")
	}
	switch entry {
	case "access_check":
		return rt.accessCheck(u, values), true, nil
	case "drive_open":
		// Provisioning creates the first committed root before activating the
		// user. Ordinary requests cannot initialize an inactive user's drive.
		if u.State != "active" {
			return nil, false, nil
		}
		result, err := rt.driveOpen(sid, u)
		return result, true, err
	case "drive_list":
		result, err := rt.driveList(sid, u, values)
		return result, true, err
	case "file_get_info":
		result, err := rt.fileGetInfo(sid, u, values)
		return result, true, err
	case "file_read":
		result, err := rt.fileRead(sid, u, values)
		return result, true, err
	case "trash_list":
		result, err := rt.trashList(sid, u)
		return result, true, err
	}
	return nil, false, nil
}

// The version and node this app is running on.
//
// Answering this through the MApp meant every phone asked the interpreter for it
// immediately after opening its drive -- and that ask, made from inside the
// request already holding the interpreter, was the deadlock. It cost sixty
// seconds and everything queued behind it, so opening the app made the next few
// screens look broken. Nothing in the answer needs the interpreter: the node is
// this service's own configuration and the version is a file in the installed
// application.
func (rt *runtime) health() map[string]any {
	return map[string]any{
		"server_version":       rt.installedVersion(),
		"node_id":              rt.cfg.NodeID,
		"status":               "ok",
		"file_provider_writes": 1,
		"storage_areas":        1,
		"node_staging":         1,
		"storage_model":        "hybrid/v1",
		"commit_mode":          "immediate",
		"catalog_search":       1,
		"catalog_pagination":   1,
		"network_drives":       1,
		"network_discovery":    1,
	}
}

// installedVersion reads the published application's own release manifest. An
// unreadable manifest is reported as unknown rather than failing the call: the
// version is shown on a settings row, and nothing depends on it.
func (rt *runtime) installedVersion() string {
	data, err := os.ReadFile(filepath.Join(rt.cfg.LeitherRoot, "lifeDrive", "lifedrive-release.json"))
	if err != nil {
		return ""
	}
	var manifest struct {
		Version string `json:"version"`
	}
	if json.Unmarshal(data, &manifest) != nil {
		return ""
	}
	return manifest.Version
}

// The MApp's authorize() admits any authenticated session in household mode and
// leaves enforcement to Leither, which accepts only the drive's author on a
// commit. Reaching here already means a signed device request resolved to an
// active membership, so the answer is the same allow with the same reason code.
func (rt *runtime) accessCheck(u *user, values map[string]string) map[string]any {
	action, kind := values["action"], values["resource_kind"]
	if !oneOf(action, "view", "modify", "publish", "delete", "manage_access") ||
		!oneOf(kind, "drive", "folder", "file", "mimei") {
		return map[string]any{
			"allowed": false, "decision": "deny",
			"reason_code":      "lifedrive.request.invalid_authorization_scope",
			"security_backend": "leither-native/v1", "action": action, "resource_kind": kind,
		}
	}
	return map[string]any{
		"allowed": true, "decision": "allow", "reason_code": "lifedrive.security.native_mimei_right",
		"security_backend": "leither-native/v1", "action": action, "resource_kind": kind,
		"uid": u.AuthorityUID, "drive_mid": u.DriveMID,
	}
}

// For a drive that is already provisioned, ensureDriveRoot does one thing: the
// committed root resolves or the drive is not usable. `work_root` is left out of
// the reply -- it is a node-internal staging path and no client reads it.
func (rt *runtime) driveOpen(sid string, u *user) (map[string]any, error) {
	if _, err := rt.rpc.FilesStat(sid, mimeiURL(u.DriveMID, "last", "/")); err != nil {
		return nil, fmt.Errorf("lifedrive.drive.open_failed")
	}
	return map[string]any{
		"drive_id": driveID, "drive_mid": u.DriveMID, "root_path": "/", "initialized": false,
		"storage_type": "file", "storage_model": "direct-filesystem/v1",
		"security_mode": "leither-native/v1",
	}, nil
}

func (rt *runtime) driveList(sid string, u *user, values map[string]string) (map[string]any, error) {
	root, err := normalizeDirectory(values["path"])
	if err != nil {
		return nil, fmt.Errorf("lifedrive.drive.list_failed")
	}
	// Older clients expect a tree; folder browsers explicitly opt out.
	recursive := values["recursive"] != "false"
	foldersOnly := values["folders_only"] == "true"
	truncated := false
	objects := []map[string]any{}
	pending := []string{root}
	for len(pending) > 0 && len(objects) < maxItems {
		directory := pending[0]
		pending = pending[1:]
		entries, listErr := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", directory))
		if listErr != nil {
			// A missing subdirectory is skipped, but a missing root the caller
			// explicitly asked for is the failure they need to hear about.
			if directory == root && (root != "/" || !recursive) {
				return nil, fmt.Errorf("lifedrive.drive.list_failed")
			}
			truncated = true
			continue
		}
		for _, link := range entries {
			if link.Name == "" || (directory == "/" && reservedRootName(link.Name)) {
				continue
			}
			isDirectory := link.Type == 1 || link.Type == 5
			if foldersOnly && !isDirectory {
				continue
			}
			if len(objects) >= maxItems {
				truncated = true
				break
			}
			path := joinPath(directory, link.Name)
			objects = append(objects, objectFromLink(path, link))
			if recursive && isDirectory {
				pending = append(pending, path)
			}
		}
	}
	return map[string]any{
		"drive_id": driveID, "drive_mid": u.DriveMID, "root_path": root, "storage_type": "file",
		"storage_model": "direct-filesystem/v1", "objects": objects, "recursive": recursive, "truncated": truncated || len(pending) > 0,
	}, nil
}

func (rt *runtime) fileGetInfo(sid string, u *user, values map[string]string) (map[string]any, error) {
	path, err := objectPath(values)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	handle, err := rt.rpc.MMOpenUrl(sid, mimeiURL(u.DriveMID, "last", path))
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	defer rt.rpc.MMClose(handle)
	stat, err := rt.rpc.MFStat(handle)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	size, err := rt.rpc.MFGetSize(handle)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	// Fall back to the name, not to octet-stream. AVPlayer decides whether it
	// can play a file from the type this reply gives, and octet-stream told it
	// "unknown container" -- AVErrorFileFormatNotRecognized, a crossed-out play
	// button on a file whose bytes were arriving perfectly well. The drive
	// listing already names the same object video/quicktime from its extension,
	// so this also stops one file being described two ways.
	mimeType, err := rt.rpc.MFGetMimeType(handle)
	if err != nil || mimeType == "" || mimeType == "application/octet-stream" {
		mimeType = mediaTypeOf(path, kindOf(path, false, ""))
	}
	return map[string]any{
		"path": path, "object_id": path, "drive_mid": u.DriveMID, "stat": stat,
		"plaintext_size": size, "media_type": mimeType, "supports_ranges": true,
	}, nil
}

func (rt *runtime) fileRead(sid string, u *user, values map[string]string) (map[string]any, error) {
	start := parseInt64(values["start"], 0)
	count := parseInt64(values["count"], maxReadChunk)
	if count > maxReadChunk {
		count = maxReadChunk
	}
	if start < 0 || count <= 0 {
		return nil, fmt.Errorf("lifedrive.request.invalid_range")
	}
	path, err := objectPath(values)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.read_failed")
	}
	handle, err := rt.rpc.MMOpenUrl(sid, mimeiURL(u.DriveMID, "last", path))
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.read_failed")
	}
	defer rt.rpc.MMClose(handle)
	size, err := rt.rpc.MFGetSize(handle)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.read_failed")
	}
	bytes, err := rt.rpc.MFGetData(handle, start, int(count))
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.read_failed")
	}
	return map[string]any{
		"object_id": path, "path": path, "start": start, "count": len(bytes),
		"eof": start+int64(len(bytes)) >= size, "plaintext_size": size, "bytes": bytes,
	}, nil
}

func (rt *runtime) trashList(sid string, u *user) (map[string]any, error) {
	entries, err := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", trashRoot))
	if err != nil {
		// An empty trash has no directory yet, which is not a failure.
		entries = nil
	}
	objects := []map[string]any{}
	for _, link := range entries {
		original, decodeErr := percentDecode(link.Name)
		if decodeErr != nil || !strings.HasPrefix(original, "/") || strings.Contains(original, "\x00") {
			continue
		}
		name := baseName(original)
		directory := link.Type == 1 || link.Type == 5
		kind := kindOf(name, directory, "")
		size := uint64(0)
		if !directory {
			size = link.Size
		}
		objects = append(objects, map[string]any{
			"object_id": original, "path": original, "original_path": original,
			"trash_path": trashRoot + "/" + link.Name, "kind": kind, "display_name": name,
			"parent_id": "root", "parent_path": "root", "media_type": mediaTypeOf(name, kind),
			"plaintext_size": size, "created_at": nil, "modified_at": nil,
			"content_id": link.Hash,
		})
	}
	return map[string]any{"objects": objects, "drive_mid": u.DriveMID}, nil
}

// objectPath accepts either spelling the MApp entries accept.
func objectPath(values map[string]string) (string, error) {
	value := values["path"]
	if value == "" {
		value = values["object_id"]
	}
	// Only immutable read operations use this helper. Trash previews address
	// the actual trashed object, never a new file occupying its original name.
	if strings.HasPrefix(value, trashRoot+"/") {
		path, _, err := normalizeTrashPath(value)
		return path, err
	}
	return normalizeObjectPath(value)
}

func objectFromLink(path string, link lsLink) map[string]any {
	directory := link.Type == 1 || link.Type == 5
	kind := kindOf(link.Name, directory, "")
	size := uint64(0)
	if !directory {
		size = link.Size
	}
	return map[string]any{
		"object_id": path, "path": path, "kind": kind, "display_name": link.Name,
		"parent_id": parentID(path), "parent_path": parentID(path), "media_type": mediaTypeOf(link.Name, kind),
		"plaintext_size": size, "content_id": link.Hash, "created_at": nil, "modified_at": nil,
	}
}

func mimeiURL(mid, version, path string) string {
	if !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	return "mm://" + mid + ":" + version + path
}

func splitCleanPath(value string) ([]string, error) {
	if strings.Contains(value, "\x00") || strings.Contains(value, "\\") {
		return nil, fmt.Errorf("invalid path")
	}
	raw := strings.Split(value, "/")
	parts := make([]string, 0, len(raw))
	for _, part := range raw {
		if part == "" {
			continue
		}
		if part == "." || part == ".." {
			return nil, fmt.Errorf("invalid path")
		}
		parts = append(parts, part)
	}
	return parts, nil
}

func normalizeDirectory(value string) (string, error) {
	if value == "" || value == "root" || value == "/" {
		return "/", nil
	}
	parts, err := splitCleanPath(value)
	if err != nil || len(parts) == 0 || reservedRootName(parts[0]) {
		return "", fmt.Errorf("invalid directory")
	}
	return "/" + strings.Join(parts, "/"), nil
}

func normalizeObjectPath(value string) (string, error) {
	parts, err := splitCleanPath(value)
	if err != nil || len(parts) == 0 || reservedRootName(parts[0]) {
		return "", fmt.Errorf("invalid path")
	}
	return "/" + strings.Join(parts, "/"), nil
}

func reservedRootName(value string) bool {
	return value == ".lifedrive-trash" || value == ".lifedrive-pending"
}

func joinPath(parent, name string) string {
	if parent == "/" {
		return "/" + name
	}
	return parent + "/" + name
}

func parentPath(path string) string {
	index := strings.LastIndex(path, "/")
	if index <= 0 {
		return "/"
	}
	return path[:index]
}

func parentID(path string) string {
	parent := parentPath(path)
	if parent == "/" {
		return "root"
	}
	return parent
}

func baseName(path string) string {
	index := strings.LastIndex(path, "/")
	if index < 0 {
		return path
	}
	return path[index+1:]
}

func extension(name string) string {
	name = strings.ToLower(name)
	index := strings.LastIndex(name, ".")
	if index < 0 || index == len(name)-1 {
		return ""
	}
	return name[index+1:]
}

func oneOf(value string, values ...string) bool {
	for _, candidate := range values {
		if candidate == value {
			return true
		}
	}
	return false
}

func kindOf(name string, directory bool, requested string) string {
	if directory {
		return "folder"
	}
	if oneOf(requested, "image", "video", "audio", "pdf", "file") {
		return requested
	}
	ext := extension(name)
	if oneOf(ext, "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff") {
		return "image"
	}
	if oneOf(ext, "mp4", "mov", "m4v", "webm", "mkv", "avi") {
		return "video"
	}
	if oneOf(ext, "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus") {
		return "audio"
	}
	if ext == "pdf" {
		return "pdf"
	}
	return "file"
}

func mediaTypeOf(name, kind string) string {
	if kind == "folder" {
		return "inode/directory"
	}
	known := map[string]string{
		"jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp",
		"heic": "image/heic", "heif": "image/heif", "avif": "image/avif", "mp4": "video/mp4", "mov": "video/quicktime",
		"m4v": "video/x-m4v", "webm": "video/webm", "mp3": "audio/mpeg", "m4a": "audio/mp4", "aac": "audio/aac",
		"wav": "audio/wav", "flac": "audio/flac", "ogg": "audio/ogg", "opus": "audio/opus", "pdf": "application/pdf",
		"txt": "text/plain", "json": "application/json",
	}
	if value := known[extension(name)]; value != "" {
		return value
	}
	return "application/octet-stream"
}

func hexValue(char byte) (byte, bool) {
	if char >= '0' && char <= '9' {
		return char - '0', true
	}
	if char >= 'a' && char <= 'f' {
		return char - 'a' + 10, true
	}
	if char >= 'A' && char <= 'F' {
		return char - 'A' + 10, true
	}
	return 0, false
}

func percentDecode(value string) (string, error) {
	result := make([]byte, 0, len(value))
	for index := 0; index < len(value); index++ {
		if value[index] != '%' {
			result = append(result, value[index])
			continue
		}
		if index+2 >= len(value) {
			return "", fmt.Errorf("invalid escape")
		}
		high, okHigh := hexValue(value[index+1])
		low, okLow := hexValue(value[index+2])
		if !okHigh || !okLow {
			return "", fmt.Errorf("invalid escape")
		}
		result = append(result, high<<4|low)
		index += 2
	}
	return string(result), nil
}

func parseInt64(value string, fallback int64) int64 {
	if value == "" {
		return fallback
	}
	parsed, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		return fallback
	}
	return parsed
}

func directoryLink(item lsLink) bool { return item.Type == 1 || item.Type == 5 }
