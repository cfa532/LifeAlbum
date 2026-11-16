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
func (s *service) finishCatalogUpload(u *user, id string) (map[string]any, error) {
	unlock := s.lockDrive(u.DriveMID)
	defer unlock()
	a, ok := s.uploads[id]
	if !ok || a.UserID != u.ID || !a.Accepted || a.ContentGeneration != u.ContentGeneration {
		return nil, errors.New("upload generation changed")
	}
	if a.Failed != "" {
		return nil, errors.New(a.Failed)
	}
	if !currentChatUpload(u, a) {
		a.Failed = "chat history was deleted; refresh the backup before uploading again"
		s.uploads[id] = a
		if err := s.saveUploads(); err != nil {
			return nil, err
		}
		return nil, errors.New(a.Failed)
	}
	if s.fatal || u.State != "active" || !active(u.Devices[a.DeviceID]) {
		return nil, errors.New("upload device revoked")
	}
	owner := *u
	owner.Devices = nil
	s.mu.Unlock()
	result, err := s.commitCatalogUpload(&owner, id, a)
	s.mu.Lock()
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

func (s *service) commitCatalogUpload(u *user, id string, a upload) (map[string]any, error) {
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
	// Import outside the catalog lock; a large file must not stall other
	// writes. A retry after an uncertain import imports the staged file again.
	cid := a.ImportedCID
	if cid == "" {
		sid, err := s.runtime.login(u)
		if err != nil {
			return nil, err
		}
		if cid, err = s.runtime.importStagedFile(sid, s.runtime.stagedPath(id), a.Size); err != nil {
			return nil, err
		}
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
	s.sweepIngress()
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
			if err := s.ensureCatalog(u); err != nil {
				failed = true
				continue
			}
			if _, err := s.finishCatalogUpload(u, id); err != nil && !errors.Is(err, errCatalogUploadConflict) {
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
}

// At startup: remove ingress files that no journal entry names (a crash
// between creating the file and journaling it), and expired transfers the
// node never accepted.
func (s *service) sweepIngress() {
	s.mu.Lock()
	defer s.mu.Unlock()
	changed := false
	for id, a := range s.uploads {
		if !a.Accepted && a.Expires < now() {
			s.discardUpload(id, s.state.Users[a.UserID], a)
			delete(s.uploads, id)
			changed = true
		}
	}
	if changed {
		_ = s.saveUploads()
	}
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
