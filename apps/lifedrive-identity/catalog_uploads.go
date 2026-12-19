package main

import (
	"errors"
	"log"
	"os"
	"path/filepath"
	"sort"
	"time"
)

func statSize(value any) int64 {
	fields, _ := normalize(value).(map[string]any)
	if size, ok := fields["size"]; ok {
		return number(size)
	}
	return number(fields["Size"])
}

// Commit an accepted upload to the catalog now. The node-staged bytes stay on
// disk until a catalog backup that contains the upload has been verified, so
// the upload journal (uploads.json) holds only unfinished or unpublished work.
// Caller holds s.mu; it is released across Leither calls.
//
// The import runs before the drive gate is taken, and the gate is held only for
// the catalog write. An import takes minutes on a busy disk; held under the
// gate, it made every other change to the drive (another upload, a delete) wait
// behind it, past the 60 s the MApp bridge gives a request. replyBy bounds the
// whole call: the import wait ends there, and a write that cannot start by then
// is left to the worker (errReplyDue).
func (s *service) finishCatalogUpload(u *user, id string, replyBy time.Time) (map[string]any, error) {
	a, err := s.committableUpload(u, id)
	if err != nil {
		return nil, err
	}
	cid := a.ImportedCID
	if cid == "" {
		owner := *u
		owner.Devices = nil
		s.mu.Unlock()
		cid, err = s.importUpload(&owner, id, a, replyBy)
		s.mu.Lock()
		if err != nil {
			return nil, err
		}
	}
	unlock := s.lockDrive(u.DriveMID)
	defer unlock()
	// The upload, device or account may have changed while s.mu was released.
	if a, err = s.committableUpload(u, id); err != nil {
		return nil, err
	}
	if time.Now().After(replyBy) {
		return nil, errReplyDue
	}
	owner := *u
	owner.Devices = nil
	s.mu.Unlock()
	result, err := s.commitCatalogUpload(&owner, id, a, cid)
	s.mu.Lock()
	ok := false
	if err != nil {
		if errors.Is(err, errCatalogUploadConflict) {
			if a, ok = s.uploads[id]; ok {
				a.Failed = err.Error()
				s.uploads[id] = a
				if saveErr := s.saveUploads(); saveErr != nil {
					return nil, saveErr
				}
			}
		}
		return nil, err
	}
	if a, ok = s.uploads[id]; ok && !a.Complete {
		object, _ := result["object"].(map[string]any)
		a.ImportedCID = str(object, "content_id")
		a.Complete = true
		a.CommittedRevision = uint64(number(result["catalog_revision"]))
		s.uploads[id] = a
		s.retireSupersededFailures(a)
		if err = s.saveUploads(); err != nil {
			return nil, err
		}
	}
	result["upload_id"] = id
	result["next_offset"] = a.Offset
	s.wakeCommits()
	return result, nil
}

// Nothing retries a failed upload, so without this its journal entry and staged
// bytes stay until the device is revoked. A later version committed by the same
// device replaces what they held. Other failures stay: for a phone's upload the
// staged bytes may be the only copy left. Caller holds s.mu and saves the journal.
func (s *service) retireSupersededFailures(committed upload) {
	for id, a := range s.uploads {
		if a.Local && a.Failed != "" && a.UserID == committed.UserID && a.DeviceID == committed.DeviceID && a.Area == committed.Area && a.Target == committed.Target && a.AcceptedAt <= committed.AcceptedAt {
			_ = os.Remove(s.runtime.stagedPath(id))
			delete(s.uploads, id)
		}
	}
}

// Caller holds s.mu. The checks an accepted upload must pass before it is
// committed; run again after any release of s.mu.
func (s *service) committableUpload(u *user, id string) (upload, error) {
	a, ok := s.uploads[id]
	if !ok || a.UserID != u.ID || !a.Accepted || a.ContentGeneration != u.ContentGeneration {
		return a, errors.New("upload generation changed")
	}
	if a.Failed != "" {
		return a, errors.New(a.Failed)
	}
	if !currentChatUpload(u, a) {
		a.Failed = "chat history was deleted; refresh the backup before uploading again"
		s.uploads[id] = a
		if err := s.saveUploads(); err != nil {
			return a, err
		}
		return a, errors.New(a.Failed)
	}
	if s.fatal || u.State != "active" || !active(u.Devices[a.DeviceID]) {
		return a, errors.New("upload device revoked")
	}
	return a, nil
}

// Imports an accepted upload's staged bytes, holding no lock. A retry after an
// uncertain import imports the staged file again; Leither returns the same CID.
func (s *service) importUpload(u *user, id string, a upload, replyBy time.Time) (string, error) {
	sid, err := s.runtime.login(u)
	if err != nil {
		return "", err
	}
	return s.runtime.importStagedFile(sid, s.runtime.stagedPath(id), a.Size, replyBy)
}

// Caller holds the drive gate, not s.mu. cid is the upload's imported content.
func (s *service) commitCatalogUpload(u *user, id string, a upload, cid string) (map[string]any, error) {
	op := "upload:" + id
	var done map[string]any
	err := s.runtime.readCatalog(u, func(ix *catalogIndex) error {
		var e error
		done, e = ix.receipt(op, "")
		return e
	})
	if err != nil || done != nil {
		return done, err
	}
	return s.runtime.writeCatalog(u, op, "", func(tx *catalogTx) (map[string]any, error) {
		o, err := tx.attach(a.Area, a.Target, a.TargetParentID, cid, a.Kind, a.Size, a.ExpectedCID)
		if err != nil {
			return nil, err
		}
		view, err := catalogView(tx, o)
		if err != nil {
			return nil, err
		}
		return map[string]any{"object": view, "upload_device": a.DeviceID, "storage_area": a.Area, "storage_state": "committed"}, nil
	})
}

// Coalesce wake-ups without blocking the caller.
func (s *service) wakeCommits() {
	select {
	case s.commitWake <- struct{}{}:
	default:
	}
}

// catalogWorker converts queued backups and retries accepted uploads that
// could not commit in their request, backs catalogs up, and retires staged
// files once a verified backup contains them. It sleeps until the next due
// backup or retry; with nothing pending it waits for a wake-up.
func (s *service) catalogWorker() {
	retry := time.Second
	var pending []string
	failed := false
	for {
		s.mu.Lock()
		if s.fatal {
			s.mu.Unlock()
			return
		}
		if len(pending) == 0 {
			pending = s.pendingUploadIDs()
		}
		// Yield to catalog publication/retirement between bounded conversion
		// batches. A large phone backlog must not postpone backups indefinitely.
		batchSize := min(16, len(pending))
		batch := pending[:batchSize]
		started := time.Now()
		processed := 0
		for _, id := range batch {
			processed++
			a := s.uploads[id]
			if !a.Accepted || a.Complete || a.Failed != "" {
				continue
			}
			u := s.state.Users[a.UserID]
			if u == nil || u.State != "active" || !active(u.Devices[a.DeviceID]) {
				continue
			}
			// A running import wakes this worker when it ends; waiting for it
			// here would only delay the other pending files.
			if s.runtime.importRunning(s.runtime.stagedPath(id)) {
				continue
			}
			if err := s.ensureCatalog(u); err != nil {
				failed = true
				continue
			}
			if _, err := s.finishCatalogUpload(u, id, time.Now().Add(importWait)); err != nil && !errors.Is(err, errCatalogUploadConflict) {
				failed = true
			}
			// One import can exceed the slice; check between files so large
			// media do not make publication wait for sixteen slow imports.
			if time.Since(started) >= 2*time.Second {
				break
			}
		}
		pending = pending[processed:]
		s.mu.Unlock()
		next := s.runtime.publishDueCatalogs()
		s.retirePublishedUploads()
		if len(pending) > 0 {
			continue
		}
		wait := time.Duration(0)
		if !next.IsZero() {
			wait = max(time.Until(next), 100*time.Millisecond)
		}
		if failed {
			if wait == 0 || retry < wait {
				wait = retry
			}
			retry = min(retry*2, time.Minute)
		} else {
			retry = time.Second
		}
		failed = false
		if wait == 0 {
			<-s.commitWake
			continue
		}
		timer := time.NewTimer(wait)
		select {
		case <-timer.C:
		case <-s.commitWake:
			timer.Stop()
		}
	}
}

// Caller holds s.mu.
func (s *service) pendingUploadIDs() []string {
	ids := []string{}
	for id, a := range s.uploads {
		if a.Local && a.Accepted && !a.Complete && a.Failed == "" {
			ids = append(ids, id)
		}
	}
	sort.Slice(ids, func(i, j int) bool {
		left, right := s.uploads[ids[i]], s.uploads[ids[j]]
		if left.AcceptedAt != right.AcceptedAt {
			return left.AcceptedAt < right.AcceptedAt
		}
		return ids[i] < ids[j]
	})
	return ids
}

func (s *service) retirePublishedUploads() {
	s.mu.Lock()
	owners := map[string]*user{}
	for _, b := range s.state.LinkBatches {
		for _, job := range b.Files {
			if job.Revision != 0 && b.matches(s.state.Users[b.UserID]) {
				if owner, err := storageUser(s.state.Users[b.UserID], "files"); err == nil {
					owners[b.UserID] = owner
				}
				break
			}
		}
	}
	for _, a := range s.uploads {
		if a.Local && a.Complete {
			if u := s.state.Users[a.UserID]; u != nil && u.CatalogMID != "" {
				copy := *u
				copy.Devices = nil
				owners[u.ID] = &copy
			}
		}
	}
	s.mu.Unlock()
	published := map[string]uint64{}
	for uid, u := range owners {
		if err := s.runtime.readCatalog(u, func(ix *catalogIndex) error {
			published[uid] = ix.published
			return nil
		}); err != nil {
			log.Printf("LifeDrive catalog unavailable for upload retirement error=%q", err.Error())
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	retired := false
	for id, a := range s.uploads {
		if p, ok := published[a.UserID]; ok && a.Local && a.Complete && a.CommittedRevision <= p {
			_ = os.Remove(s.runtime.stagedPath(id))
			delete(s.uploads, id)
			retired = true
		}
	}
	if retired {
		_ = s.saveUploads()
	}
	// Like device uploads, retain the original until a verified backup
	// includes the transaction that attached its CID to the catalog.
	changed := false
	for key, b := range s.state.LinkBatches {
		if !b.matches(s.state.Users[b.UserID]) || owners[b.UserID] == nil || owners[b.UserID].CatalogMID != b.CatalogMID {
			continue
		}
		for id, job := range b.Files {
			if job.Revision == 0 || job.Revision > published[b.UserID] {
				continue
			}
			if err := os.Remove(job.stagedPath(id)); err != nil && !os.IsNotExist(err) {
				continue
			}
			delete(b.Files, id)
			changed = true
		}
		if len(b.Files) == 0 {
			delete(s.state.LinkBatches, key)
		}
	}
	if changed {
		_ = s.save()
	}
}

// At startup: remove ingress files that no journal entry names (a crash
// between creating the file and journaling it), and expired transfers the
// node never accepted.
func (s *service) sweepIngress() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireIdleUploads()
	live := map[string]bool{}
	for id, up := range s.state.LinkUploads {
		if up.SpoolDir != "" {
			live[filepath.Base(up.stagedPath(id))] = true
		}
	}
	for _, b := range s.state.LinkBatches {
		for id, job := range b.Files {
			live[filepath.Base(job.stagedPath(id))] = true
		}
	}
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
}

// Authenticated recovery of a completed transfer after its journal entry has
// been retired: the catalog's operation receipt answers for it.
func (s *service) catalogUploadReceipt(u *user, deviceID, id string) (map[string]any, error) {
	if !shareToken(id) {
		return nil, errors.New("invalid upload ID")
	}
	owner := *u
	owner.Devices = nil
	s.mu.Unlock()
	var result map[string]any
	err := s.runtime.readCatalog(&owner, func(ix *catalogIndex) error {
		var e error
		result, e = ix.receipt("upload:"+id, "")
		return e
	})
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	if result == nil || str(result, "upload_device") != deviceID {
		return nil, errors.New("upload expired or belongs to another device")
	}
	object, _ := result["object"].(map[string]any)
	result["upload_id"] = id
	result["next_offset"] = number(object["plaintext_size"])
	return result, nil
}
