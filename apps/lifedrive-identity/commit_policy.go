package main

import (
	"time"
)

// When queued backups are committed.
//
// A commit pins the container's whole tree (see backup_containers.go), and
// nobody is waiting for a phone's backups the moment they arrive: the node
// already lists accepted uploads and serves their bytes before any commit.
// Backups are therefore committed in quiet hours, when their owner asks, or
// when the queue grows large or old. Other nodes see them only after a commit,
// because synchronization carries the committed version alone.
const (
	// Node local time.
	commitWindowStartHour = 2
	commitWindowEndHour   = 5
	commitQueueFiles      = 500
	commitQueueBytes      = int64(2 * 1024 * 1024 * 1024)
	commitQueueMaxAge     = int64(24 * 60 * 60)
	commitBackoffStart    = time.Minute
	commitBackoffMax      = 30 * time.Minute
)

// backoff paces commit attempts to one container after failures, so an
// unresponsive Leither is not handed a new waiting call every pass.
type backoff struct {
	failures int
	next     time.Time
}

// commitDue reports whether the batch's queue should be committed now.
// Caller holds s.mu.
func (s *service) commitDue(batch []string, clock time.Time) bool {
	first, ok := s.uploads[batch[0]]
	if !ok {
		return false
	}
	if first.Area != "backups" || s.commitRequested[first.UserID] {
		return true
	}
	if hour := clock.Hour(); hour >= commitWindowStartHour && hour < commitWindowEndHour {
		return true
	}
	files := 0
	bytes := int64(0)
	oldest := int64(0)
	for _, a := range s.uploads {
		if !a.Local || !a.Accepted || a.Complete || a.Failed != "" || a.UserID != first.UserID || a.Area != first.Area || a.DeviceID != first.DeviceID {
			continue
		}
		files++
		bytes += a.Size
		if oldest == 0 || a.AcceptedAt < oldest {
			oldest = a.AcceptedAt
		}
	}
	// Uploads accepted before AcceptedAt was recorded count as old.
	return files >= commitQueueFiles || bytes >= commitQueueBytes || clock.Unix()-oldest >= commitQueueMaxAge
}

// clearCommitRequests drops requests whose user has nothing left to commit.
// Caller holds s.mu.
func (s *service) clearCommitRequests() {
	for uid := range s.commitRequested {
		waiting := false
		for _, a := range s.uploads {
			if a.Local && a.Accepted && !a.Complete && a.Failed == "" && a.UserID == uid {
				waiting = true
				break
			}
		}
		if !waiting {
			delete(s.commitRequested, uid)
		}
	}
}

// requestCommit asks for the user's queued backups to be committed on the
// next pass. It returns how many files and bytes are waiting. Caller holds
// s.mu.
func (s *service) requestCommit(u *user) map[string]any {
	files := 0
	bytes := int64(0)
	for _, a := range s.uploads {
		if a.Local && a.Accepted && !a.Complete && a.Failed == "" && a.UserID == u.ID && a.Area == "backups" {
			files++
			bytes += a.Size
		}
	}
	if files > 0 {
		if s.commitRequested == nil {
			s.commitRequested = map[string]bool{}
		}
		s.commitRequested[u.ID] = true
	}
	return map[string]any{"requested": files > 0, "queued_files": files, "queued_bytes": bytes}
}

// commitAllowed reports whether a container is outside its backoff. Caller
// holds s.mu.
func (s *service) commitAllowed(mid string, clock time.Time) bool {
	return !clock.Before(s.commitBackoff[mid].next)
}

// recordCommit updates a container's backoff after an attempt: success resets
// it, and a failure that left nothing committed doubles the wait. Caller holds
// s.mu.
func (s *service) recordCommit(mid string, committed, failed bool, clock time.Time) {
	if s.commitBackoff == nil {
		s.commitBackoff = map[string]backoff{}
	}
	if committed || !failed {
		delete(s.commitBackoff, mid)
		return
	}
	b := s.commitBackoff[mid]
	b.failures++
	wait := commitBackoffStart << (b.failures - 1)
	if b.failures > 6 || wait > commitBackoffMax {
		wait = commitBackoffMax
	}
	b.next = clock.Add(wait)
	s.commitBackoff[mid] = b
}
