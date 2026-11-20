package main

import (
	"errors"
	"time"
)

// Folder snapshots and their recursive pin can outlast the MApp bridge's
// 60-second deadline. Opted-in clients submit once and poll by the same token;
// the existing share publisher still owns validation, locking and publication.
type shareCreation struct {
	UserID      string
	Area        string
	Fingerprint string
	Finished    time.Time
	Error       string
}

// Called with s.mu held. The worker enters the normal authenticated dispatch
// path after this request returns; no long-running MApp invocation is retained.
func (s *service) beginShareCreation(u *user, d *device, r request) (map[string]any, error) {
	token := r.Values["token"]
	if !shareToken(token) {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	area, err := storageArea(r.Values["storage_area"])
	if err != nil {
		return nil, err
	}
	values := make(map[string]string, len(r.Values))
	for key, value := range r.Values {
		if key != "async" && key != "operation_id" {
			values[key] = value
		}
	}
	fingerprint := digest(catalogJSON(values))
	if job := s.shareJobs[token]; job != nil {
		if job.UserID != u.ID || job.Area != area || job.Fingerprint != fingerprint {
			return nil, errors.New("lifedrive.share.invalid_token")
		}
		return s.shareCreationStatus(u, area, token)
	}
	if s.state.Shares[token] != nil {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	running := 0
	for existingToken, job := range s.shareJobs {
		if !job.Finished.IsZero() {
			if time.Since(job.Finished) > 15*time.Minute {
				delete(s.shareJobs, existingToken)
			}
			continue
		}
		if job.UserID == u.ID {
			return nil, errors.New("A share link is already being created. Wait for it to finish.")
		}
		running++
	}
	if running >= 8 || len(s.shareJobs) >= 1024 {
		return nil, errors.New("household service busy")
	}
	if s.shareJobs == nil {
		s.shareJobs = map[string]*shareCreation{}
	}
	job := &shareCreation{UserID: u.ID, Area: area, Fingerprint: fingerprint}
	s.shareJobs[token] = job
	r.Values = values
	go s.runShareCreation(d.PublicKey, r, job)
	return map[string]any{"status": "creating"}, nil
}

func (s *service) runShareCreation(key string, r request, job *shareCreation) {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, err := s.dispatch(key, r)
	if err != nil {
		job.Error = err.Error()
	}
	job.Finished = time.Now()
}

// Status is an owner-only journal read. It never waits for the publication's
// drive gate. Completed shares remain discoverable after a service restart;
// interrupted jobs are reported as interrupted, never automatically replayed.
func (s *service) shareCreationStatus(u *user, area, token string) (map[string]any, error) {
	if !shareToken(token) {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	if job := s.shareJobs[token]; job != nil {
		if job.UserID != u.ID || job.Area != area {
			return nil, errors.New("lifedrive.share.not_found")
		}
		if job.Finished.IsZero() {
			return map[string]any{"status": "creating"}, nil
		}
		if job.Error != "" {
			return map[string]any{"status": "failed", "error": job.Error}, nil
		}
	}
	record := s.state.Shares[token]
	if record == nil || record.UserID != u.ID || record.Area != area || record.Revoked || record.expired() {
		return nil, errors.New("lifedrive.share.not_found")
	}
	if record.CID == "" {
		return map[string]any{"status": "failed", "error": "Share creation was interrupted. Create a new link."}, nil
	}
	return map[string]any{"status": "complete", "share": record.view()}, nil
}
