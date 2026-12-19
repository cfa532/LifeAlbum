package main

import (
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Upload links for household users: somebody with no LifeDrive account sends
// files into one of a user's Files folders.
//
// This is the service-owned version of the MApp's upload_link_entries.go and
// pending_entries.go, which cannot run in household mode: their deliveries were
// written by an application session with rights on a node-wide drive, and a
// household drive is private to its user. Here the service writes with that
// user's own authority, through the same native upload path its devices use.
//
// A visitor never names a path: they send a filename, and the file lands in
// /.lifedrive-pending/<token>/ under that name, numbered only if the name is
// already waiting there, so it cannot overwrite anything. It waits there until the owner
// keeps it (into the folder the link named) or discards it, and is discarded
// automatically after 30 days unkept. The password is
// required, the size limit is checked on every chunk, and a file counts against
// the link when it lands. See docs/LIFEDRIVE_PENDING_DELIVERIES.md.

const (
	pendingRoot        = "/.lifedrive-pending"
	maxUploadLinkBytes = int64(20) << 30
	// How long a transfer may sit idle before its staged bytes are released, so an interrupted upload
	// can be picked up again the next day.
	linkUploadIdleSeconds = 24 * 60 * 60
	maxLinkUploads        = 16
	// When every slot is taken, a transfer idle this long gives its slot to a new file. Longer than the
	// browser's whole retry backoff, so a transfer that is still being sent is never the one released.
	linkUploadEvictIdleSeconds = 60
	// A delivery nobody keeps or discards is discarded after this long.
	deliveryRetentionSeconds = 30 * 24 * 60 * 60
)

// A transfer in progress over an upload link. Its journal and isolated scratch
// object let an interrupted transfer reopen on the next begin.
type linkUpload struct {
	PersistedAt int64
	FileKey     string
	Token       string
	Viewer      string
	Name        string
	// The folder, relative to the link's folder, that a file chosen as part of a folder came from.
	// Empty for a file sent on its own.
	Dir        string
	Size       int64
	Offset     int64
	Handle     string
	Scratch    string
	SpoolDir   string `json:"spool_dir,omitempty"`
	Batch      string `json:"batch,omitempty"`
	Expires    int64
	Busy       bool `json:"-"`
	Completing bool `json:"-"` // legacy completion reserves quota while mu is released
}

// When a delivery arrived in a link's holding folder. Leither's listings carry no
// file times, so arrival is recorded here, keyed by user and path.
type heldDelivery struct {
	UserID    string `json:"user_id"`
	Path      string `json:"path"`
	ArrivedAt int64  `json:"arrived_at"`
}

func deliveryKey(userID, path string) string { return userID + ":" + path }

type linkError struct {
	code    string
	details map[string]any
}

func (e *linkError) Error() string { return e.code }

func linkFailure(code string, details map[string]any) error {
	return &linkError{code: code, details: details}
}

// linkUpload serves one visitor call forwarded by the MApp. Failures are
// returned as data, like HouseholdShareOpen, so the MApp can report the same
// error codes its own upload-link entries used.
func (s *service) linkUpload(packet string) map[string]any {
	var values map[string]string
	if json.Unmarshal([]byte(packet), &values) != nil || values == nil {
		return map[string]any{"link_error": "lifedrive.request.invalid_upload"}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	result, err := s.linkUploadLocked(values)
	if err != nil {
		var failure *linkError
		if errors.As(err, &failure) {
			log.Printf("LifeDrive link upload failed code=%s", failure.code)
			answer := map[string]any{"link_error": failure.code}
			if failure.details != nil {
				answer["details"] = failure.details
			}
			return answer
		}
		return map[string]any{"link_error": "lifedrive.upload.write_failed"}
	}
	return result
}

// Caller holds s.mu. Every call re-validates the link, as the MApp did, rather
// than trusting an earlier step.
func (s *service) linkUploadLocked(v map[string]string) (map[string]any, error) {
	if s.fatal {
		return nil, linkFailure("lifedrive.upload.begin_failed", nil)
	}
	if s.state.LinkUploads == nil {
		s.state.LinkUploads = map[string]linkUpload{}
	}
	s.expireLinkUploads()
	token, viewer, password := v["token"], v["viewer"], v["password_hash"]
	if !shareToken(token) || !shareToken(viewer) || password != "" && !shareDigest(password) {
		return nil, linkFailure("lifedrive.share.invalid_token", nil)
	}
	r := s.state.Shares[token]
	if r == nil || r.Revoked || r.Kind != "upload" || r.PasswordHash == "" {
		return nil, linkFailure("lifedrive.share.not_found", nil)
	}
	account := s.state.Users[r.UserID]
	if account == nil || account.State != "active" {
		return nil, linkFailure("lifedrive.share.not_found", nil)
	}
	if r.expired() {
		return nil, linkFailure("lifedrive.share.expired", nil)
	}
	if password == "" {
		return nil, linkFailure("lifedrive.share.password_required", nil)
	}
	if subtle.ConstantTimeCompare([]byte(password), []byte(r.PasswordHash)) != 1 {
		return nil, linkFailure("lifedrive.share.password_invalid", nil)
	}
	owner, err := storageUser(account, "files")
	if err != nil {
		return nil, linkFailure("lifedrive.share.not_found", nil)
	}
	if batch := v["batch_id"]; batch != "" {
		if !shareToken(batch) {
			return nil, linkFailure("lifedrive.request.invalid_upload", nil)
		}
		// Bind control messages to the same link and browser as the files.
		v["batch_id"] = digest(token + ":" + viewer + ":" + batch)
	}
	switch v["op"] {
	case "batch":
		return s.controlLinkBatch(v["batch_id"], v["batch_action"])
	case "begin":
		return s.linkUploadBegin(owner, r, viewer, v)
	case "write":
		return s.linkUploadWrite(owner, r, viewer, v)
	case "complete":
		return s.linkUploadComplete(owner, r, viewer, v)
	case "abort":
		return s.linkUploadAbort(owner, r, viewer, v)
	}
	return nil, linkFailure("lifedrive.request.invalid_upload", nil)
}

func (s *service) linkUploadBegin(owner *user, r *managedShare, viewer string, v map[string]string) (map[string]any, error) {
	// Setup only opens or creates a private scratch object. Keep retries for
	// this drive serialized, independently of catalog and delivery commits.
	wait := uploadPhase("link_begin_queue")
	unlock := s.lockDrive("link-upload:" + owner.DriveMID)
	wait()
	defer unlock()
	if !s.linkUploadAvailable(owner, r) {
		return nil, linkFailure("lifedrive.share.not_found", nil)
	}
	name := cleanName(v["name"])
	size := parseInt64(v["size"], -1)
	dir, validDir := cleanRelativeDir(v["dir"])
	if name == "" || size < 0 || !validDir {
		return nil, linkFailure("lifedrive.request.invalid_upload", nil)
	}
	if size > r.MaxBytes {
		return nil, linkFailure("lifedrive.upload.too_large", map[string]any{"max_bytes": r.MaxBytes, "size": size})
	}
	key := v["file_key"]
	if key != "" && !shareDigest(key) {
		return nil, linkFailure("lifedrive.request.invalid_upload", nil)
	}
	viewerHash := digest(viewer)
	if key != "" {
		// The browser may have lost a completion reply before the catalog
		// has a receipt. Never charge the link or stage those bytes twice.
		for _, batch := range s.state.LinkBatches {
			for _, job := range batch.Files {
				if job.Token == r.Token && job.Viewer == viewerHash && job.FileKey == key {
					if job.Name != name || job.Dir != dir || job.Size != size {
						return nil, linkFailure("lifedrive.request.invalid_upload", nil)
					}
					return stagedLinkResult(r, job.linkUpload), nil
				}
			}
		}
	}
	for id, up := range s.state.LinkUploads {
		if key == "" || up.Token != r.Token || up.Viewer != viewerHash || up.FileKey != key {
			continue
		}
		if up.Busy {
			return nil, linkFailure("lifedrive.upload.busy", nil)
		}
		if up.Name != name || up.Dir != dir || up.Size != size {
			return nil, linkFailure("lifedrive.request.invalid_upload", nil)
		}
		up.Busy = true
		s.state.LinkUploads[id] = up
		s.mu.Unlock()
		if owner.CatalogMID != "" {
			held, lookupErr := s.runtime.linkUploadHoldReceipt(owner, id)
			if lookupErr != nil {
				s.mu.Lock()
				up.Busy = false
				s.state.LinkUploads[id] = up
				return nil, linkFailure("lifedrive.upload.begin_failed", nil)
			}
			if held != nil {
				s.mu.Lock()
				up.Busy = false
				if !s.linkUploadAvailable(owner, r) {
					s.state.LinkUploads[id] = up
					return nil, linkFailure("lifedrive.share.not_found", nil)
				}
				up.Offset = up.Size
				up.Expires = now() + linkUploadIdleSeconds
				s.state.LinkUploads[id] = up
				return linkBeginResult(id, name, up.Size, r.MaxBytes, owner.CatalogMID != ""), nil
			}
		}
		handle, offset, openErr := s.runtime.reopenLinkUpload(owner, id, up)
		s.mu.Lock()
		up.Busy = false
		available := s.linkUploadAvailable(owner, r)
		if !available || openErr != nil || offset < 0 || offset > size {
			s.state.LinkUploads[id] = up
			if handle != "" {
				s.mu.Unlock()
				_ = s.runtime.rpc.MMClose(handle)
				s.mu.Lock()
			}
			if !available {
				return nil, linkFailure("lifedrive.share.not_found", nil)
			}
			return nil, linkFailure("lifedrive.upload.begin_failed", nil)
		}
		up.Handle, up.Offset, up.Expires = handle, offset, now()+linkUploadIdleSeconds
		if up.SpoolDir != "" {
			up.Batch = v["batch_id"]
			s.touchLinkBatch(up.Batch)
		}
		s.state.LinkUploads[id] = up
		if err := s.save(); err != nil {
			return nil, err
		}
		return linkBeginResult(id, name, offset, r.MaxBytes, owner.CatalogMID != ""), nil
	}
	// Give a new upload priority over background imports even while its
	// first receipt lookup is opening a cold catalog.
	s.linkUploadAdmissions++
	defer func() { s.linkUploadAdmissions-- }()
	// Look up completion before enforcing the remaining quota. Re-selecting a
	// whole folder is safe even when successful files have consumed the link.
	if key != "" && owner.CatalogMID != "" {
		share := *r
		s.mu.Unlock()
		lookup := uploadPhase("link_begin_receipt")
		done, lookupErr := s.runtime.completedLinkFile(owner, &share, viewer, key, dir, name, size)
		lookup()
		s.mu.Lock()
		if !s.linkUploadAvailable(owner, r) {
			return nil, linkFailure("lifedrive.share.not_found", nil)
		}
		if lookupErr != nil {
			return nil, linkFailure("lifedrive.upload.begin_failed", nil)
		}
		if done != nil {
			done["uploads_used"] = r.Uploads
			return done, nil
		}
	}
	if r.Uploads >= r.MaxViewers {
		return nil, linkFailure("lifedrive.share.exhausted", nil)
	}
	if len(s.state.LinkUploads)+s.linkUploadAdmissions > maxLinkUploads && !s.evictIdleLinkUpload() {
		return nil, linkFailure("lifedrive.upload.begin_failed", nil)
	}
	// Catalog deliveries can import a private staged file at completion. Older
	// drives and transfers keep their existing scratch MiMei storage.
	id := randomID()
	up := linkUpload{FileKey: key, Token: r.Token, Viewer: digest(viewer), Name: name, Dir: dir, Size: size}
	if owner.CatalogMID != "" {
		up.Batch = v["batch_id"]
		s.touchLinkBatch(up.Batch)
		up.SpoolDir = s.cfg.LinkUploadSpool
		if up.SpoolDir == "" {
			var err error
			up.SpoolDir, err = filepath.Abs(filepath.Join(s.cfg.StateDir, "incoming"))
			if err != nil {
				return nil, linkFailure("lifedrive.upload.begin_failed", nil)
			}
		}
	}
	s.mu.Unlock()
	staging := uploadPhase("link_begin_staging")
	var err error
	if up.SpoolDir != "" {
		err = createStagedFile(up.stagedPath(id))
	} else {
		var result map[string]any
		result, err = s.runtime.entry(owner, "upload_begin", map[string]string{
			"name": name, "size": fmt.Sprint(size), "parent_path": "/", "upload_token": randomID(),
		}, nil)
		up.Handle, up.Scratch = str(result, "upload_id"), str(result, "scratch_mid")
	}
	staging()
	s.mu.Lock()
	if err != nil {
		return nil, linkFailure("lifedrive.upload.begin_failed", nil)
	}
	available := s.linkUploadAvailable(owner, r)
	if !available || r.Uploads >= r.MaxViewers {
		go s.runtime.discardLinkUpload(owner, id, up)
		if !available {
			return nil, linkFailure("lifedrive.share.not_found", nil)
		}
		return nil, linkFailure("lifedrive.share.exhausted", nil)
	}
	up.PersistedAt = now()
	up.Expires = up.PersistedAt + linkUploadIdleSeconds
	s.state.LinkUploads[id] = up
	// Saved, so a restart can still release this transfer's staging object.
	saving := uploadPhase("link_begin_save")
	err = s.save()
	saving()
	if err != nil {
		return nil, linkFailure("lifedrive.upload.begin_failed", nil)
	}
	return linkBeginResult(id, name, 0, r.MaxBytes, owner.CatalogMID != ""), nil
}

// Caller holds mu. Setup allows other operations to change the link or
// account while it is waiting for storage.
func (s *service) linkUploadAvailable(owner *user, r *managedShare) bool {
	account := s.state.Users[r.UserID]
	return !s.fatal && s.state.Shares[r.Token] == r && !r.Revoked && !r.expired() &&
		account != nil && account.State == "active" && account.DriveMID == owner.DriveMID &&
		account.CatalogMID == owner.CatalogMID && account.ContentGeneration == owner.ContentGeneration
}

func (up linkUpload) stagedPath(id string) string {
	return filepath.Join(up.SpoolDir, digest("link:"+id))
}

func (rt *runtime) reopenLinkUpload(owner *user, id string, up linkUpload) (string, int64, error) {
	if up.SpoolDir != "" {
		info, err := os.Stat(up.stagedPath(id))
		if err != nil {
			return "", 0, err
		}
		if !info.Mode().IsRegular() {
			return "", 0, errors.New("invalid staged upload")
		}
		return "", info.Size(), nil
	}
	_ = rt.rpc.MMClose(up.Handle)
	sid, err := rt.login(owner)
	if err != nil {
		return "", 0, err
	}
	handle, err := rt.rpc.MMOpen(sid, up.Scratch, "cur")
	if err != nil {
		return handle, 0, err
	}
	offset, err := rt.rpc.MFGetSize(handle)
	return handle, offset, err
}

func (rt *runtime) discardLinkUpload(owner *user, id string, up linkUpload) {
	if up.SpoolDir != "" {
		_ = os.Remove(up.stagedPath(id))
		return
	}
	_, _ = rt.entry(owner, "upload_abort", map[string]string{"upload_id": up.Handle, "scratch_mid": up.Scratch}, nil)
}

func linkBeginResult(id, name string, offset, maxBytes int64, resumable bool) map[string]any {
	return map[string]any{"resume_supported": resumable, "max_bytes": maxBytes, "upload_id": id, "name": name, "next_offset": offset,
		"chunk_size": uploadInitialChunkSize, "min_chunk_size": uploadMinChunkSize,
		"max_chunk_size": uploadMaxChunkSize, "expires_in_seconds": linkUploadIdleSeconds}
}
func linkStoredResult(r *managedShare, name string, size int64) map[string]any {
	return map[string]any{"stored": true, "display_name": name, "plaintext_size": size,
		"uploads_used": r.Uploads, "max_uploads": r.MaxViewers}
}

const (
	maxRelativeDirDepth  = 16
	maxRelativeDirLength = 1024
)

// A sender who chooses a whole folder sends each file with the folder it sat in, relative to the folder
// they chose, so the structure can be rebuilt when the owner keeps the files. Every part has to be an
// ordinary name: nothing here may reach above the link's folder or name something the drive reserves.
func cleanRelativeDir(value string) (string, bool) {
	if value == "" {
		return "", true
	}
	if len(value) > maxRelativeDirLength {
		return "", false
	}
	parts := strings.Split(value, "/")
	if len(parts) > maxRelativeDirDepth {
		return "", false
	}
	for _, part := range parts {
		if part == "" || cleanName(part) != part {
			return "", false
		}
	}
	return strings.Join(parts, "/"), true
}

// transfer finds a transfer belonging to this link and this visitor.
func (s *service) transfer(r *managedShare, viewer, id string) (linkUpload, error) {
	up, ok := s.state.LinkUploads[id]
	if !ok || up.Token != r.Token || up.Viewer != digest(viewer) {
		return linkUpload{}, linkFailure("lifedrive.upload.expired", nil)
	}
	// A call still running for this transfer is temporary, not a bad chunk: the
	// browser waits it out instead of failing the file.
	if up.Busy {
		return linkUpload{}, linkFailure("lifedrive.upload.busy", nil)
	}
	return up, nil
}

func (s *service) linkUploadWrite(owner *user, r *managedShare, viewer string, v map[string]string) (map[string]any, error) {
	id := v["upload_id"]
	up, err := s.transfer(r, viewer, id)
	if err != nil {
		return nil, err
	}
	chunk, decodeErr := base64.StdEncoding.DecodeString(v["chunk"])
	offset := parseInt64(v["offset"], -1)
	if decodeErr != nil || len(chunk) == 0 || len(chunk) > uploadMaxChunkSize || offset != up.Offset {
		return nil, linkFailure("lifedrive.request.invalid_chunk", nil)
	}
	// Checked per chunk as well as on completion, so a link cannot be used to
	// fill the drive by streaming past the size it declared.
	if end := offset + int64(len(chunk)); end > up.Size || end > r.MaxBytes {
		return nil, linkFailure("lifedrive.upload.too_large", map[string]any{"max_bytes": r.MaxBytes})
	}
	up.Busy = true
	s.state.LinkUploads[id] = up
	s.mu.Unlock()
	var next int64
	if up.SpoolDir != "" {
		phase := uploadPhase("link_write_staged")
		var written int
		written, err = writeStagedChunk(up.stagedPath(id), chunk, offset)
		next = offset + int64(written)
		phase()
	} else {
		var written map[string]any
		written, err = s.runtime.entry(owner, "upload_write", map[string]string{"upload_id": up.Handle, "offset": fmt.Sprint(offset)}, chunk)
		next = number(written["next_offset"])
	}
	s.mu.Lock()
	current, live := s.state.LinkUploads[id]
	if !live {
		return nil, linkFailure("lifedrive.upload.write_failed", nil)
	}
	current.Busy = false
	if err != nil {
		s.state.LinkUploads[id] = current
		return nil, linkFailure("lifedrive.upload.write_failed", nil)
	}
	if next <= offset || next > offset+int64(len(chunk)) {
		s.state.LinkUploads[id] = current
		return nil, linkFailure("lifedrive.upload.write_failed", nil)
	}
	current.Offset = next
	s.touchLinkBatch(current.Batch)
	previousExpiry := up.PersistedAt
	current.Expires = now() + linkUploadIdleSeconds
	s.state.LinkUploads[id] = current
	if now()-previousExpiry >= 60 {
		current.PersistedAt = now()
		s.state.LinkUploads[id] = current
		if err := s.save(); err != nil {
			return nil, err
		}
	}
	return map[string]any{"upload_id": id, "offset": offset, "received": next - offset, "next_offset": current.Offset}, nil
}

func (s *service) linkUploadComplete(owner *user, r *managedShare, viewer string, v map[string]string) (map[string]any, error) {
	id := v["upload_id"]
	if batch := s.state.LinkBatches[v["batch_id"]]; batch != nil {
		if job := batch.Files[id]; job != nil && job.Size == parseInt64(v["size"], -1) {
			return stagedLinkResult(r, job.linkUpload), nil
		}
	}
	up, err := s.transfer(r, viewer, id)
	if err != nil {
		return nil, err
	}
	if parseInt64(v["size"], -1) != up.Size || up.Offset != up.Size {
		return nil, linkFailure("lifedrive.request.invalid_completion", nil)
	}
	if r.Uploads >= r.MaxViewers {
		return nil, linkFailure("lifedrive.share.exhausted", nil)
	}
	remaining := r.MaxViewers - r.Uploads
	for _, other := range s.state.LinkUploads {
		if other.Token == r.Token && other.Completing {
			remaining--
		}
	}
	if remaining <= 0 {
		return nil, linkFailure("lifedrive.upload.busy", nil)
	}
	if up.Batch != "" && up.SpoolDir != "" && owner.CatalogMID != "" {
		if up.Batch != v["batch_id"] {
			return nil, linkFailure("lifedrive.request.invalid_upload", nil)
		}
		return s.queueLinkUpload(owner, r, id, up)
	}
	holding := pendingRoot + "/" + r.Token
	up.Busy, up.Completing = true, true
	s.state.LinkUploads[id] = up
	// The same per-drive gate as every other mutation of this user's drive.
	unlock := s.lockDrive(owner.DriveMID)
	defer unlock()
	share := *r
	s.mu.Unlock()
	// Kept under the name it was sent with. The upload path refuses a name that
	// already exists rather than writing over it, so a second file of the same
	// name on this link is numbered instead.
	target := ""
	if owner.CatalogMID != "" {
		target, err = s.runtime.catalogHoldUpload(owner, share, id, up)
	} else {
		for attempt := 1; attempt <= maxNameAttempts; attempt++ {
			target = joinPath(holding, numberedName(up.Name, attempt))
			_, err = s.runtime.entry(owner, "upload_complete", map[string]string{
				"upload_id": up.Handle, "scratch_mid": up.Scratch, "target_path": target, "size": fmt.Sprint(up.Size),
			}, nil)
			if err == nil || err.Error() != "lifedrive.file.already_exists" {
				break
			}
		}
	}
	s.mu.Lock()
	if err != nil {
		if current, live := s.state.LinkUploads[id]; live {
			current.Busy, current.Completing = false, false
			s.state.LinkUploads[id] = current
		}
		return nil, linkFailure("lifedrive.upload.complete_failed", nil)
	}
	delete(s.state.LinkUploads, id)
	if s.state.Deliveries == nil {
		s.state.Deliveries = map[string]*heldDelivery{}
	}
	s.state.Deliveries[deliveryKey(owner.ID, target)] = &heldDelivery{UserID: owner.ID, Path: target, ArrivedAt: now()}
	uploads, limit := r.Uploads+1, r.MaxViewers
	if record := s.state.Shares[r.Token]; record != nil {
		record.Uploads++
		uploads, limit = record.Uploads, record.MaxViewers
	}
	if err := s.save(); err != nil {
		return nil, linkFailure("lifedrive.upload.complete_failed", nil)
	}
	if up.SpoolDir != "" {
		go s.runtime.discardLinkUpload(owner, id, up)
	}
	// A link the owner made with automatic approval keeps the file at once. The file is already
	// held and recorded, so a keep that fails leaves it held for the owner as for any other link.
	approved := false
	if r.AutoApprove {
		s.mu.Unlock()
		_, keepErr := s.runtime.pendingAccept(owner, target, r.Path, baseName(target))
		s.mu.Lock()
		if keepErr == nil {
			delete(s.state.Deliveries, deliveryKey(owner.ID, target))
			if err := s.save(); err != nil {
				return nil, linkFailure("lifedrive.upload.complete_failed", nil)
			}
			approved = true
		}
	}
	// "held", not "stored in the drive": unless approved automatically, the file waits for the owner.
	return map[string]any{
		"stored": true, "held_for_owner": !approved, "display_name": up.Name,
		"plaintext_size": up.Size, "uploads_used": uploads, "max_uploads": limit,
	}, nil
}

func (s *service) linkUploadAbort(owner *user, r *managedShare, viewer string, v map[string]string) (map[string]any, error) {
	id := v["upload_id"]
	for _, batch := range s.state.LinkBatches {
		if job := batch.Files[id]; job != nil && job.Token == r.Token && job.Viewer == digest(viewer) {
			return map[string]any{"upload_id": id, "state": "staged"}, nil
		}
	}
	up, err := s.transfer(r, viewer, id)
	if err != nil {
		return nil, err
	}
	delete(s.state.LinkUploads, id)
	_ = s.save()
	s.mu.Unlock()
	s.runtime.discardLinkUpload(owner, id, up)
	s.mu.Lock()
	return map[string]any{"upload_id": id, "state": "aborted"}, nil
}

// sweepLinkUploads runs for the life of the service. Every minute it releases
// transfers idle for linkUploadIdleSeconds and discards deliveries left unkept
// for deliveryRetentionSeconds. A resumed transfer reopens its persisted scratch
// object; process-local handles are never reused after a service restart.
func (s *service) sweepLinkUploads() {
	s.mu.Lock()
	for id, up := range s.state.LinkUploads {
		up.Handle, up.Busy = "", false
		s.state.LinkUploads[id] = up
	}
	s.mu.Unlock()
	for {
		s.mu.Lock()
		if !s.fatal {
			s.expireLinkUploads()
			s.discardStaleDeliveries()
			// Checked each minute, so a stalled upload is freed even when no
			// other upload begins.
			s.expireIdleUploads()
		}
		s.mu.Unlock()
		time.Sleep(time.Minute)
	}
}

// Caller holds s.mu. Idle transfers release their staging objects.
func (s *service) expireLinkUploads() {
	removed := false
	for id, up := range s.state.LinkUploads {
		if up.Busy || up.Expires >= now() {
			continue
		}
		delete(s.state.LinkUploads, id)
		removed = true
		s.releaseLinkUpload(id, up)
	}
	if removed {
		_ = s.save()
	}
}

// Caller holds s.mu, with every slot taken. A transfer whose sender stopped keeps its slot for
// linkUploadIdleSeconds so it can resume, but that must not refuse new files on every link for a
// day: the least recently written idle transfer gives up its slot. Its sender, if they come back,
// is told the transfer expired and the browser starts that file again.
func (s *service) evictIdleLinkUpload() bool {
	victim, oldest := "", int64(0)
	for id, up := range s.state.LinkUploads {
		lastWrite := up.Expires - linkUploadIdleSeconds
		if up.Busy || now()-lastWrite < linkUploadEvictIdleSeconds {
			continue
		}
		if victim == "" || up.Expires < oldest {
			victim, oldest = id, up.Expires
		}
	}
	if victim == "" {
		return false
	}
	up := s.state.LinkUploads[victim]
	delete(s.state.LinkUploads, victim)
	s.releaseLinkUpload(victim, up)
	return s.save() == nil
}

// Caller holds s.mu. Aborts a removed transfer's staging object in the background.
func (s *service) releaseLinkUpload(id string, up linkUpload) {
	if up.SpoolDir != "" {
		go s.runtime.discardLinkUpload(nil, id, up)
		return
	}
	record := s.state.Shares[up.Token]
	if record == nil {
		return
	}
	account := s.state.Users[record.UserID]
	if account == nil {
		return
	}
	owner, err := storageUser(account, "files")
	if err != nil {
		return
	}
	go s.runtime.discardLinkUpload(owner, id, up)
}

// Caller holds s.mu. A delivery is discarded exactly as the owner's Discard does,
// under the same per-drive gate as every other change to that drive.
func (s *service) discardStaleDeliveries() {
	stale := []string{}
	for key, held := range s.state.Deliveries {
		if held.ArrivedAt+deliveryRetentionSeconds <= now() {
			stale = append(stale, key)
		}
	}
	for _, key := range stale {
		held := s.state.Deliveries[key]
		if held == nil {
			continue
		}
		account := s.state.Users[held.UserID]
		if account == nil {
			delete(s.state.Deliveries, key)
			_ = s.save()
			continue
		}
		owner, err := storageUser(account, "files")
		if err != nil {
			continue
		}
		unlock := s.lockDrive(owner.DriveMID)
		if s.fatal || s.state.Deliveries[key] != held {
			unlock()
			continue
		}
		s.mu.Unlock()
		err = s.runtime.pendingReject(owner, held.Path)
		s.mu.Lock()
		// Already gone (kept or discarded) is as good as discarded here.
		if err == nil || err.Error() == "lifedrive.pending.not_found" {
			delete(s.state.Deliveries, key)
			_ = s.save()
		}
		unlock()
	}
}

// How many numbered names are tried before a delivery or a keep gives up.
const maxNameAttempts = 100

// numberedName is the name as sent for the first attempt, then "name (2).ext",
// "name (3).ext", the way a desktop names a second copy.
func numberedName(name string, attempt int) string {
	if attempt <= 1 {
		return name
	}
	base, ext := name, ""
	if index := strings.LastIndex(name, "."); index > 0 {
		base, ext = name[:index], name[index:]
	}
	return fmt.Sprintf("%s (%d)%s", base, attempt, ext)
}

// pendingDeliveryPath accepts exactly one delivery in a link's holding folder:
// three segments, the middle one a share token, the last a clean file name. It is
// strict so the pending operations cannot move or delete anything else.
func pendingDeliveryPath(value string) (path, token, name string, err error) {
	parts, err := splitCleanPath(value)
	if err != nil || len(parts) != 3 || "/"+parts[0] != pendingRoot || !shareToken(parts[1]) {
		return "", "", "", errors.New("lifedrive.pending.invalid_path")
	}
	name = cleanName(parts[2])
	if name == "" || name != parts[2] {
		return "", "", "", errors.New("lifedrive.pending.invalid_path")
	}
	return pendingRoot + "/" + parts[1] + "/" + name, parts[1], name, nil
}

// Where an upload may land: an ordinary drive path, or one delivery in a link's
// holding folder. Target paths are always set by this service -- from
// upload_begin, a link record or the node staging worker -- never by a client.
func uploadTargetPath(value string) (string, error) {
	if path, err := normalizeObjectPath(value); err == nil {
		return path, nil
	}
	path, _, _, err := pendingDeliveryPath(value)
	return path, err
}

// ---- The owner's side ---------------------------------------------------------

// Called with s.mu held, for an active user and device.
func (s *service) pendingEntry(u *user, d *device, r request) (map[string]any, error) {
	if area, err := storageArea(r.Values["storage_area"]); err != nil || area != "files" {
		return nil, errors.New("lifedrive.pending.invalid_path")
	}
	destinations := map[string]string{}
	for token, record := range s.state.Shares {
		if record.UserID == u.ID && record.Kind == "upload" && !record.Revoked {
			destinations[token] = record.Path
		}
	}
	if r.Op == "pending_list" {
		discardAt := map[string]int64{}
		for _, held := range s.state.Deliveries {
			if held.UserID == u.ID {
				discardAt[held.Path] = held.ArrivedAt + deliveryRetentionSeconds
			}
		}
		s.mu.Unlock()
		result, err := s.runtime.pendingList(u, destinations, discardAt)
		s.mu.Lock()
		return result, err
	}
	path, token, name, err := pendingDeliveryPath(r.Values["pending_path"])
	if err != nil {
		return nil, err
	}
	unlock := s.lockDrive(u.DriveMID)
	defer unlock()
	if s.fatal || u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked or not enrolled")
	}
	if r.Op == "pending_reject" {
		s.mu.Unlock()
		err = s.runtime.pendingReject(u, path)
		s.mu.Lock()
		if err != nil {
			return nil, err
		}
		delete(s.state.Deliveries, deliveryKey(u.ID, path))
		if err := s.save(); err != nil {
			return nil, err
		}
		return map[string]any{"pending_path": path, "rejected": true}, nil
	}
	destination := destinations[token]
	if requested := r.Values["destination_parent"]; requested != "" {
		if destination, err = normalizeDirectory(requested); err != nil {
			return nil, errors.New("lifedrive.pending.invalid_destination")
		}
	}
	if destination == "" {
		// The link that admitted this file is gone. Rather than guessing a folder,
		// say so: the owner names one or discards the delivery.
		return nil, errors.New("lifedrive.pending.destination_unknown")
	}
	s.mu.Unlock()
	target, err := s.runtime.pendingAccept(u, path, destination, name)
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	delete(s.state.Deliveries, deliveryKey(u.ID, path))
	if err := s.save(); err != nil {
		return nil, err
	}
	return map[string]any{"pending_path": path, "destination_path": target, "accepted": true}, nil
}

func (rt *runtime) pendingList(u *user, destinations map[string]string, discardAt map[string]int64) (map[string]any, error) {
	deliveries := []map[string]any{}
	if u.CatalogMID != "" {
		var err error
		deliveries, err = rt.catalogDeliveryList(u, destinations)
		if err != nil {
			return nil, err
		}
	}
	sid, err := rt.login(u)
	if err != nil {
		return nil, err
	}
	tokens, err := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", pendingRoot))
	if err != nil {
		// No holding folder yet simply means nothing has been sent.
		return map[string]any{"deliveries": deliveries}, nil
	}
	for _, folder := range tokens {
		if !shareToken(folder.Name) || !(folder.Type == 1 || folder.Type == 5) {
			continue
		}
		files, listErr := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", pendingRoot+"/"+folder.Name))
		if listErr != nil {
			continue
		}
		for _, link := range files {
			if link.Name == "" || len(deliveries) >= maxItems {
				continue
			}
			path := pendingRoot + "/" + folder.Name + "/" + link.Name
			delivery := objectFromLink(path, link)
			delivery["token"] = folder.Name
			delivery["pending_path"] = path
			// Empty when the link is gone; the client then asks where it goes.
			delivery["destination"] = destinations[folder.Name]
			// When it is discarded unless kept. Absent for a delivery that has no
			// recorded arrival.
			if at, known := discardAt[path]; known {
				delivery["discard_at"] = at
			}
			deliveries = append(deliveries, delivery)
		}
	}
	return map[string]any{"deliveries": deliveries}, nil
}

// Keeps a delivery. The name stays as delivered, suffix and all: accepting is
// not the moment to give up the protection that suffix gives.
func (rt *runtime) pendingAccept(u *user, path, destination, name string) (string, error) {
	if u.CatalogMID != "" {
		return rt.catalogAcceptDelivery(u, path, destination, name)
	}

	sid, err := rt.login(u)
	if err != nil {
		return "", err
	}
	if err := rt.resetUploadStage(sid, u); err != nil {
		return "", errors.New("lifedrive.drive.staging_unavailable")
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, path)); err != nil {
		return "", errors.New("lifedrive.pending.not_found")
	}
	if _, err := rt.ensureDirectory(sid, workPath(u, destination)); err != nil {
		return "", errors.New("lifedrive.pending.accept_failed")
	}
	// A name already in the folder is numbered rather than refusing the keep.
	target := ""
	for attempt := 1; ; attempt++ {
		if attempt > maxNameAttempts {
			return "", errors.New("lifedrive.file.already_exists")
		}
		target = joinPath(destination, numberedName(name, attempt))
		if _, err := rt.rpc.FilesStat(sid, workPath(u, target)); err != nil {
			break
		}
	}
	if err := rt.rpc.FilesMv(sid, workPath(u, path), workPath(u, target), false); err != nil {
		return "", errors.New("lifedrive.pending.accept_failed")
	}
	if _, err := rt.commit(sid, u); err != nil {
		_ = rt.resetUploadStage(sid, u)
		return "", errors.New("lifedrive.pending.accept_failed")
	}
	return target, nil
}

// Discards a delivery outright rather than trashing it: the trash is for things
// the owner once had, and this is a thing they have just declined to have.
func (rt *runtime) pendingReject(u *user, path string) error {
	if u.CatalogMID != "" {
		handled, err := rt.catalogRejectDelivery(u, path)
		if handled || err != nil {
			return err
		}
	}
	sid, err := rt.login(u)
	if err != nil {
		return err
	}
	if err := rt.resetUploadStage(sid, u); err != nil {
		return errors.New("lifedrive.drive.staging_unavailable")
	}
	if _, err := rt.rpc.FilesStat(sid, workPath(u, path)); err != nil {
		return errors.New("lifedrive.pending.not_found")
	}
	if err := rt.rpc.FilesRm(sid, workPath(u, path), false, true); err != nil {
		return errors.New("lifedrive.pending.reject_failed")
	}
	if _, err := rt.commit(sid, u); err != nil {
		_ = rt.resetUploadStage(sid, u)
		return errors.New("lifedrive.pending.reject_failed")
	}
	return nil
}

// Whether a committed Files folder exists, for an upload link's destination.
func (rt *runtime) folderExists(u *user, path string) bool {
	if u.CatalogMID != "" {
		found := false
		err := rt.readCatalog(u, func(ix *catalogIndex) error {
			o, err := catalogResolve(ix, "files", path)
			found = err == nil && o.Kind == "folder"
			return nil
		})
		return err == nil && found
	}

	if path == "/" {
		return true
	}
	sid, err := rt.login(u)
	if err != nil {
		return false
	}
	entries, err := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", parentPath(path)))
	if err != nil {
		return false
	}
	for _, item := range entries {
		if item.Name == baseName(path) {
			return item.Type == 1 || item.Type == 5
		}
	}
	return false
}
