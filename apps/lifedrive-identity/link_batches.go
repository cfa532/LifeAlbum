package main

import (
	"errors"
	"log"
	"os"
	"time"
)

// A batch is keyed by a digest of the link, browser and random batch ID.
// Its files have already consumed quota. They are no longer resumable scratch
// uploads and must survive slot eviction, share expiry and service restarts.
type linkBatch struct {
	UserID       string
	CatalogMID   string
	Generation   uint64
	LastActivity int64 // zero once the sender finishes
	Paused       bool
	Files        map[string]*queuedLinkFile
}

type queuedLinkFile struct {
	linkUpload
	Received   int64
	Revision   uint64 // hold receipt's revision, pending verified catalog backup
	retryAfter time.Time
}

const linkBatchIdleSeconds = 15 * 60

func stagedLinkResult(r *managedShare, up linkUpload) map[string]any {
	result := linkStoredResult(r, up.Name, up.Size)
	result["storage_state"] = "staged"
	return result
}

// Called under s.mu after checking the transfer, declared length and quota.
// Chunk writes already sync the bytes. Move the receipt and increment quota
// in one atomic state replacement before acknowledging the sender.
func (s *service) queueLinkUpload(owner *user, r *managedShare, id string, up linkUpload) (map[string]any, error) {
	info, err := os.Stat(up.stagedPath(id))
	if err != nil || !info.Mode().IsRegular() || info.Size() != up.Size {
		return nil, linkFailure("lifedrive.upload.complete_failed", nil)
	}
	if s.state.LinkBatches == nil {
		s.state.LinkBatches = make(map[string]*linkBatch)
	}
	b := s.state.LinkBatches[up.Batch]
	if b == nil {
		b = &linkBatch{UserID: owner.ID, CatalogMID: owner.CatalogMID, Generation: owner.ContentGeneration, Files: make(map[string]*queuedLinkFile)}
		s.state.LinkBatches[up.Batch] = b
	}
	if !b.matches(owner) {
		return nil, linkFailure("lifedrive.share.not_found", nil)
	}
	b.LastActivity, b.Paused = now(), false
	b.Files[id] = &queuedLinkFile{linkUpload: up, Received: time.Now().UnixNano()}
	delete(s.state.LinkUploads, id)
	r.Uploads++
	if err := s.save(); err != nil {
		return nil, linkFailure("lifedrive.upload.complete_failed", nil)
	}
	return stagedLinkResult(r, up), nil
}

func (b *linkBatch) matches(u *user) bool {
	return u != nil && u.State == "active" && u.ID == b.UserID && u.CatalogMID == b.CatalogMID && u.ContentGeneration == b.Generation
}

func (s *service) touchLinkBatch(key string) {
	if b := s.state.LinkBatches[key]; b != nil {
		b.LastActivity, b.Paused = now(), false
	}
}

// A lost finish message or closed tab cannot strand accepted files forever.
// A live tab renews the batch during pauses and long individual transfers.
func (s *service) controlLinkBatch(key, action string) (map[string]any, error) {
	if key == "" || !oneOf(action, "finish", "active", "paused") {
		return nil, linkFailure("lifedrive.request.invalid_upload", nil)
	}
	b := s.state.LinkBatches[key]
	if b != nil && b.LastActivity != 0 {
		if action == "finish" {
			b.LastActivity, b.Paused = 0, false
			if err := s.save(); err != nil {
				return nil, err
			}
			select {
			case s.linkBatchWake <- struct{}{}:
			default:
			}
		} else {
			b.LastActivity, b.Paused = now(), action == "paused"
			// Persist renewals even if no file writes occur while paused.
			if err := s.save(); err != nil {
				return nil, err
			}
		}
	}
	return map[string]any{"ok": true}, nil
}

// Choose a single file across all links, in receipt order. Give a new batch
// priority between imports. Paused batches do not block unrelated senders.
func (s *service) nextLinkFile() (string, *queuedLinkFile) {
	if s.linkUploadAdmissions != 0 {
		return "", nil
	}
	cutoff := now() - linkBatchIdleSeconds
	for _, up := range s.state.LinkUploads {
		if up.Busy || (up.Batch != "" && s.state.LinkBatches[up.Batch] == nil && up.Expires-linkUploadIdleSeconds > cutoff) {
			return "", nil
		}
	}
	var id string
	var next *queuedLinkFile
	for _, b := range s.state.LinkBatches {
		if b.LastActivity > cutoff {
			if b.Paused {
				continue
			}
			return "", nil
		}
		if !b.matches(s.state.Users[b.UserID]) {
			continue
		}
		for k, job := range b.Files {
			if job.Revision == 0 && !time.Now().Before(job.retryAfter) && (next == nil || job.Received < next.Received) {
				id, next = k, job
			}
		}
	}
	return id, next
}

func (s *service) linkBatchWorker() {
	tick := time.NewTicker(time.Minute)
	defer tick.Stop()
	for {
		s.mu.Lock()
		if s.fatal {
			s.mu.Unlock()
			return
		}
		id, job := s.nextLinkFile()
		if job != nil {
			if err := s.convertLinkFile(id, job); err != nil {
				job.retryAfter = time.Now().Add(time.Minute)
				log.Print("LifeDrive link conversion deferred; retaining staged file for retry")
			}
			s.mu.Unlock()
			continue
		}
		s.mu.Unlock()
		select {
		case <-s.linkBatchWake:
			// Leave room for the sender to start a second batch.
			time.Sleep(2 * time.Second)
		case <-tick.C:
			// A cold catalog loaded by retirement after startup can still
			// need publication even when no new files are being received.
			s.mu.Lock()
			if len(s.state.LinkBatches) != 0 {
				s.wakeCommits()
			}
			s.mu.Unlock()
		}
	}
}

// Caller holds s.mu. Import without holding the drive gate. Only the catalog
// write and optional auto-approval need to serialize with owner mutations.
func (s *service) convertLinkFile(id string, job *queuedLinkFile) error {
	b := s.state.LinkBatches[job.Batch]
	owner, err := storageUser(s.state.Users[b.UserID], "files")
	if err != nil {
		return err
	}
	s.mu.Unlock()
	held, err := s.runtime.linkUploadHoldReceipt(owner, id)
	var cid string
	if err == nil && held == nil {
		var sid string
		sid, err = s.runtime.login(owner)
		if err == nil {
			// Receipt lookup and login can take a while on a busy node.
			// Yield if another sender started uploading in the meantime.
			s.mu.Lock()
			if _, next := s.nextLinkFile(); s.fatal || next != job {
				return nil
			}
			s.mu.Unlock()
			cid, err = s.runtime.importStagedFile(sid, job.stagedPath(id), job.Size, time.Time{})
		}
	}
	s.mu.Lock()
	if err != nil {
		return err
	}
	unlock := s.lockDrive(owner.DriveMID)
	defer unlock()
	if s.fatal || !b.matches(s.state.Users[b.UserID]) {
		return errors.New("delivery owner changed")
	}
	if held == nil {
		s.mu.Unlock()
		held, err = s.runtime.catalogHoldCID(owner, job.Token, id, job.linkUpload, cid)
		s.mu.Lock()
		if err != nil {
			return err
		}
	}
	target := str(held, "pending_path")
	revision := number(held["catalog_revision"])
	if target == "" || revision <= 0 {
		return errors.New("invalid delivery receipt")
	}
	// Once acknowledged, a delivery survives revocation. Without a live
	// destination it stays in Needs your approval for the owner to place.
	approved := false
	if r := s.state.Shares[job.Token]; r != nil && r.UserID == owner.ID && r.AutoApprove && !r.Revoked && !r.expired() {
		dest := r.Path
		s.mu.Unlock()
		_, err = s.runtime.pendingAccept(owner, target, dest, baseName(target))
		s.mu.Lock()
		approved = err == nil
	}
	if !approved {
		if s.state.Deliveries == nil {
			s.state.Deliveries = map[string]*heldDelivery{}
		}
		s.state.Deliveries[deliveryKey(owner.ID, target)] = &heldDelivery{UserID: owner.ID, Path: target, ArrivedAt: now()}
	}
	job.Revision = uint64(revision)
	if err := s.save(); err != nil {
		return err
	}
	s.wakeCommits()
	return nil
}
